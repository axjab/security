#!/usr/bin/env python3
"""Run the repo's real `fido` PAM file through the real libpam.

Only the two helpers (fido-prompt, fido-auth) are replaced by mock scripts;
the rules, control values and jump counts come from the repo's `fido` as-is.
Offline, no root, no key, nothing written outside a temp dir.
"""
import ctypes
import glob
import os
import pathlib
import pwd
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIDO = ROOT / 'pam' / 'fido'
HELPERS = {
    'gate': '/usr/local/libexec/fido-prompt',
    'auth': '/usr/local/libexec/fido-auth',
}
PAM_SUCCESS = 0
FAILURES = []


def find_modules():
    for d in sorted(glob.glob('/usr/lib/*/security')) + ['/lib/security',
                                                         '/usr/lib/security']:
        if all(os.path.exists(os.path.join(d, m))
               for m in ('pam_exec.so', 'pam_permit.so', 'pam_deny.so')):
            return d
    sys.exit('FAIL setup (pam_exec/pam_permit/pam_deny not found)')


MODULES = find_modules()

LIBPAM = ctypes.CDLL('libpam.so.0')


class Conv(ctypes.Structure):
    _fields_ = [('conv', ctypes.c_void_p), ('appdata_ptr', ctypes.c_void_p)]


LIBPAM.pam_start_confdir.argtypes = [ctypes.c_char_p, ctypes.c_char_p,
                                    ctypes.POINTER(Conv), ctypes.c_char_p,
                                    ctypes.POINTER(ctypes.c_void_p)]
LIBPAM.pam_start_confdir.restype = ctypes.c_int
LIBPAM.pam_authenticate.argtypes = [ctypes.c_void_p, ctypes.c_int]
LIBPAM.pam_authenticate.restype = ctypes.c_int
LIBPAM.pam_end.argtypes = [ctypes.c_void_p, ctypes.c_int]
LIBPAM.pam_end.restype = ctypes.c_int
LIBPAM.pam_strerror.argtypes = [ctypes.c_void_p, ctypes.c_int]
LIBPAM.pam_strerror.restype = ctypes.c_char_p

USER = os.fsencode(pwd.getpwuid(os.getuid()).pw_name)


def write_mock(path, name, trace, code):
    path.write_text('#!/bin/sh\n'
                    f'echo {name} >> "{trace}"\n'
                    f'exit {code}\n')
    path.chmod(0o755)


def run(name, gate=0, auth=0, password=True, expect_success=True,
        expect_trace=None, mutate=None, remove_fido=False):
    """Build a confdir, authenticate once, compare result and trace."""
    with tempfile.TemporaryDirectory(prefix='fido-pam-') as td:
        d = pathlib.Path(td)
        trace = d / 'trace'
        trace.touch()
        text = FIDO.read_text()
        for key, real in HELPERS.items():
            if real not in text:
                sys.exit(f'FAIL setup ({real} not found in {FIDO}; '
                         'the test would not exercise the helpers)')
            mock = d / f'mock-{key}'
            write_mock(mock, key, trace, gate if key == 'gate' else auth)
            text = text.replace(real, str(mock))
        if mutate:
            text = mutate(text)
        fido = d / 'fido'
        if not remove_fido:
            fido.write_text(text)
        # The password stand-in is itself a traced mock (exit 0 = correct
        # password), so no extra marker rule shifts the jump counts: PAM
        # jumps from the included fido cross into these caller rules.
        password_mock = d / 'mock-password'
        write_mock(password_mock, 'password', trace, 0 if password else 1)
        # Same shape as Debian 13 common-auth (pam_unix line replaced).
        # Absolute include: a relative one would resolve against /etc/pam.d.
        (d / 'svc').write_text(
            f'@include {fido}\n'
            f'auth [success=1 default=ignore] {MODULES}/pam_exec.so quiet '
            f'quiet_log {password_mock}\n'
            f'auth requisite {MODULES}/pam_deny.so\n'
            f'auth required {MODULES}/pam_permit.so\n')
        handle = ctypes.c_void_p()
        rc = LIBPAM.pam_start_confdir(b'svc', USER, ctypes.byref(Conv()),
                                      os.fsencode(d), ctypes.byref(handle))
        if rc != PAM_SUCCESS:
            # sudo cannot authenticate at all: a refusal, not a success.
            code, msg = rc, 'pam_start_confdir failed'
        else:
            code = LIBPAM.pam_authenticate(handle, 0)
            msg = LIBPAM.pam_strerror(handle, code).decode()
            LIBPAM.pam_end(handle, code)
        got = trace.read_text().splitlines()
    problems = []
    if (code == PAM_SUCCESS) != expect_success:
        problems.append(f'pam_authenticate={code} ({msg}), '
                        f'expected {"success" if expect_success else "refusal"}')
    if expect_trace is not None and got != expect_trace:
        problems.append(f'trace={got}, expected {expect_trace}')
    report(name, not problems, '; '.join(problems))


def report(name, ok, details=''):
    if ok:
        print('PASS', name)
    else:
        print(f'FAIL {name} ({details})')
        FAILURES.append(name)


# Both helpers must run as root: pam_exec runs its program with the
# caller's REAL user id unless the rule says seteuid, and under sudo that is
# the user. Then fido-auth refuses (it must be root) and FIDO silently
# falls back to the password; found in the test container, 2026-12-20.
for key, real in HELPERS.items():
    rule = [line for line in FIDO.read_text().splitlines()
            if not line.lstrip().startswith('#') and line.rstrip().endswith(real)
            or (' ' + real + ' ') in line and not line.lstrip().startswith('#')]
    report(f'the {key} rule runs as root (seteuid)',
           len(rule) == 1 and 'seteuid' in rule[0].split(),
           f'rule: {rule}')

# Normal flow through the real fido rules.
run('gate 0, auth 0: FIDO success, password not reached',
    gate=0, auth=0, password=False, expect_success=True,
    expect_trace=['gate', 'auth'])
run('gate 0, auth 1, correct password: falls back, succeeds',
    gate=0, auth=1, password=True, expect_success=True,
    expect_trace=['gate', 'auth', 'password'])
run('gate 0, auth 1, wrong password: denied',
    gate=0, auth=1, password=False, expect_success=False,
    expect_trace=['gate', 'auth', 'password'])
run('gate 1 (no key), correct password: auth skipped, succeeds',
    gate=1, auth=0, password=True, expect_success=True,
    expect_trace=['gate', 'password'])
run('gate 1 (no key), wrong password: denied',
    gate=1, auth=0, password=False, expect_success=False,
    expect_trace=['gate', 'password'])
run('gate 130 (Ctrl+C), correct password: auth skipped, succeeds',
    gate=130, auth=0, password=True, expect_success=True,
    expect_trace=['gate', 'password'])
run('gate 130 (Ctrl+C), wrong password: denied',
    gate=130, auth=0, password=False, expect_success=False,
    expect_trace=['gate', 'password'])

# Lockout guards: why /etc/pam.d/fido must exist before sudo includes it,
# and why jump counts must match the rules. Both refuse a CORRECT password.
run('lockout guard: missing fido refuses correct password',
    gate=1, password=True, expect_success=False, expect_trace=[],
    remove_fido=True)


def overjump(text):
    if 'default=1]' not in text:
        sys.exit('FAIL setup (default=1 not found in fido)')
    return text.replace('default=1]', 'default=2]', 1)


# The jump leaves fido and skips the caller's password rule, landing on
# pam_deny: the password is never asked for.
run('lockout guard: default=2 overjump skips password, refuses',
    gate=1, password=True, expect_success=False, expect_trace=['gate'],
    mutate=overjump)


def overjump3(text):
    return overjump(text).replace('default=2]', 'default=3]', 1)


# Danger guard: one more and the jump also skips pam_deny, landing on
# pam_permit. With no key and a WRONG password, sudo is granted: no
# authentication at all. This documents real PAM behaviour (docs/FLOW.md,
# step 3); if it ever stops holding, revisit those docs.
run('danger guard: default=3 overjump grants sudo with no password',
    gate=1, password=False, expect_success=True, expect_trace=['gate'],
    mutate=overjump3)

if FAILURES:
    print(f'{len(FAILURES)} failed')
    sys.exit(1)
