#!/usr/bin/env python3
"""Offline PTY and Linux-PAM control-flow tests. No key/system changes.

Part 1 runs the same supervisor scenarios against BOTH fido-auth versions,
the Python script and the Go port (cmd/fido-auth), to show they behave the
same. Both refuse non-root callers, so the test copies switch that one check
off: by text replacement for Python, at link time for Go. Runs as anyone.
"""
import ctypes
import os
import pathlib
import pty
import shutil
import signal
import subprocess
import sys
import tempfile
import termios
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
FAILURES = []
TEST_TIMEOUT = 1  # touch timeout for tests, instead of 30 s


def make_mocks(folder):
    """Fake pamtester (records its pid, sleeps, exits) and fido-prompt."""
    mock = folder / 'pamtester'
    mock.write_text('#!/bin/sh\necho $$ > "$MOCK_PIDFILE"\n'
                    'sleep "${MOCK_DELAY:-0}"\nexit "$MOCK_RESULT"\n')
    mock.chmod(0o755)
    notice = folder / 'prompt'
    notice.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$TEST_NOTICES"\n')
    notice.chmod(0o755)
    return mock, notice


def python_impl(folder, mock, notice):
    auth = folder / 'fido-auth.py'
    text = (ROOT / 'fido-auth').read_text()
    for old, new in (('"/usr/bin/pamtester"', repr(str(mock))),
                     ('"/usr/local/libexec/fido-prompt"', repr(str(notice))),
                     ('TOUCH_TIMEOUT = 30', f'TOUCH_TIMEOUT = {TEST_TIMEOUT}'),
                     ('os.geteuid() != 0 or ', '')):
        if old not in text:
            sys.exit(f'FAIL setup: {old} not found in fido-auth')
        text = text.replace(old, new)
    auth.write_text(text)
    auth.chmod(0o755)
    return auth, None


def go_impl(folder, mock, notice):
    if shutil.which('go') is None:
        return None, 'go is not installed'
    auth = folder / 'fido-auth.go'
    flags = ' '.join((f'-X main.pamtester={mock}', f'-X main.notice={notice}',
                      '-X main.requireRoot=false',
                      f'-X main.touchTimeoutSeconds={TEST_TIMEOUT}'))
    env = dict(os.environ, CGO_ENABLED='0', GOTOOLCHAIN='local')
    built = subprocess.run(('go', 'build', '-buildvcs=false', '-o', str(auth), '-ldflags', flags,
                            './cmd/fido-auth'), cwd=ROOT, env=env,
                           capture_output=True, text=True)
    if built.returncode != 0:
        sys.exit(f'FAIL setup: go build failed\n{built.stderr}')
    return auth, None


def group_gone(pid):
    try:
        os.killpg(pid, 0)
    except ProcessLookupError:
        return True
    return False


def simulate(impl, auth, folder, name, fake_return, interrupt=False,
             delay='0.1', expected_notice=None):
    label = f'[{impl}] {name}'
    notices = folder / f'notices-{impl}-{len(FAILURES)}-{time.monotonic_ns()}'
    pidfile = folder / 'pid'
    pidfile.unlink(missing_ok=True)
    master, slave = pty.openpty()
    before = termios.tcgetattr(slave)
    env = dict(os.environ, PAM_USER='root', PAM_TTY=os.ttyname(slave),
               MOCK_RESULT=str(fake_return), MOCK_DELAY=delay,
               MOCK_PIDFILE=str(pidfile), TEST_NOTICES=str(notices))
    problems = []
    proc = subprocess.Popen((str(auth),), env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE)
    if interrupt:
        time.sleep(0.4)
        os.write(master, b'\x03')
    try:
        code = proc.wait(timeout=TEST_TIMEOUT + 3)
    except subprocess.TimeoutExpired:
        proc.kill()
        code = None
        problems.append('stuck: did not exit')
    if termios.tcgetattr(slave) != before:
        problems.append('TTY was not restored')
    got = notices.read_text().splitlines() if notices.exists() else []
    if expected_notice is None:
        expected_notice = ('skipped' if interrupt
                           else 'accepted' if fake_return == 0 else 'wrong')
    if got != ['touch', expected_notice]:
        problems.append(f'notices {got}, expected {["touch", expected_notice]}')
    if code is not None and (code == 0) != (expected_notice == 'accepted'):
        problems.append(f'exit {code}')
    if pidfile.exists():
        pid = int(pidfile.read_text())
        time.sleep(0.2)
        if not group_gone(pid):
            os.killpg(pid, signal.SIGKILL)
            problems.append('pamtester left running')
    os.close(master)
    os.close(slave)
    if problems:
        print(f'FAIL {label} ({"; ".join(problems)})')
        FAILURES.append(label)
    else:
        print('PASS', label)


with tempfile.TemporaryDirectory(prefix='fido-auth-test-') as temp:
    folder = pathlib.Path(temp)
    mock, notice = make_mocks(folder)
    for impl, build in (('python', python_impl), ('go', go_impl)):
        auth, skip = build(folder, mock, notice)
        if skip:
            print(f'SKIP [{impl}] supervisor scenarios: {skip}')
            continue
        simulate(impl, auth, folder, 'verified FIDO gives success', 0)
        simulate(impl, auth, folder, 'failed FIDO never gives success', 1)
        simulate(impl, auth, folder, 'Ctrl+C during touch falls back, kills pamtester',
                 0, interrupt=True, delay='20')
        simulate(impl, auth, folder, 'touch timeout falls back, kills pamtester',
                 0, delay='20', expected_notice='skipped')

# Validate real Linux-PAM control actions, replacing the executable with a mock.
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
MODULES = '/usr/lib/x86_64-linux-gnu/security'


def pam_scenario(name, gate, worker, password, expected):
    with tempfile.TemporaryDirectory(prefix='fido-pam-test-') as td:
        d = pathlib.Path(td)
        marker = d / 'marker'
        trace = d / 'trace'
        marker.write_text('#!/bin/sh\n'
                          f'echo "$1" >> "{trace}"\n'
                          f'case "$1" in gate) exit {gate} ;; auth) exit {worker} ;; esac\n')
        marker.chmod(0o755)
        pw = 'permit' if password else 'deny'
        (d / 'test').write_text('\n'.join([
            f'auth [success=ignore default=1] {MODULES}/pam_exec.so quiet quiet_log {marker} gate',
            f'auth [success=done default=ignore] {MODULES}/pam_exec.so quiet quiet_log {marker} auth',
            f'auth [default=ignore] {MODULES}/pam_exec.so quiet quiet_log {marker} password',
            f'auth required {MODULES}/pam_{pw}.so',
        ]) + '\n')
        handle = ctypes.c_void_p()
        assert LIBPAM.pam_start_confdir(b'test', b'root', ctypes.byref(Conv()),
                                       os.fsencode(d), ctypes.byref(handle)) == 0
        code = LIBPAM.pam_authenticate(handle, 0)
        LIBPAM.pam_end(handle, code)
        assert (code == 0) == expected, (name, code)
        got = trace.read_text().splitlines()
        wanted = ['gate'] + ([] if gate else ['auth'])
        if not (gate == 0 and worker == 0):
            wanted += ['password']
        assert got == wanted, (name, got, wanted)
        print('PASS', name)


pam_scenario('PAM FIDO success short-circuits', 0, 0, False, True)
pam_scenario('PAM FIDO failure falls to password', 0, 1, True, True)
pam_scenario('PAM FIDO failure incorrect password denied', 0, 1, False, False)
pam_scenario('PAM skipped gate uses password', 130, 0, True, True)
pam_scenario('PAM no key and incorrect password denied', 1, 0, False, False)

if FAILURES:
    print(f'{len(FAILURES)} failed')
    sys.exit(1)
