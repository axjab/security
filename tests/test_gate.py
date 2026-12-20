#!/usr/bin/env python3
"""Offline insertion-gate tests, mocked FIDO detection, real pseudo-terminal."""
import os
import pathlib
import pty
import subprocess
import tempfile
import termios
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
NEVER = None  # device never appears during the scenario
YUBIKEY = '/dev/hidraw5: vendor=0x1050, product=0x0407 (Yubico YubiKey OTP+FIDO+CCID)'
FEITIAN = '/dev/hidraw3: vendor=0x096e, product=0x0858 (FT ePass FIDO)'


def wait_for_raw_mode(slave, proc, name):
    # Ctrl+C is only readable as a byte once the gate has cleared ISIG/ICANON;
    # before that the line discipline would swallow it. Wait for that state
    # instead of guessing a start-up delay.
    deadline = time.monotonic() + 3
    while termios.tcgetattr(slave)[3] & termios.ICANON:
        if proc.poll() is not None or time.monotonic() > deadline:
            proc.kill()
            raise AssertionError((name, 'gate never entered raw mode'))
        time.sleep(.005)


REGISTERED = 'tester:KH1,PUBKEY,es256,+presence\n'


def read_tty(master):
    """Everything the gate wrote to the terminal so far."""
    os.set_blocking(master, False)
    data = b''
    try:
        while chunk := os.read(master, 4096):
            data += chunk
    except BlockingIOError:
        pass
    return data.decode(errors='replace')


def scenario(name, ready_delay, expected, interrupt=False, timeout=9,
             device=YUBIKEY, mappings=REGISTERED, user='tester', shown=None,
             within=None):
    """Run the gate; `fido2-token -L` lists `device` from `ready_delay` on.

    `mappings` is the registered-keys file (None: missing); `shown`, text
    that must appear on the terminal; `within`, seconds the gate may take.
    """
    with tempfile.TemporaryDirectory(prefix='fido-gate-test-') as td:
        d = pathlib.Path(td)
        ready_flag = d / 'fido-ready'
        # sh mock using only the test builtin: no interpreter start-up per
        # poll, and device state is set by the test, not by wall-clock time.
        fido = d / 'fido2-token'
        fido.write_text(f'#!/bin/sh\nif [ -e "{ready_flag}" ]; then\n'
                        f"    echo '{device}'\n"
                        'fi\n')
        fido.chmod(0o755)
        keys = d / 'u2f_mappings'
        if mappings is not None:
            keys.write_text(mappings)
        worker = d / 'fido-worker'
        worker.write_text(f'auth required pam_u2f.so authfile={keys}\n')
        gate = d / 'fido-prompt'
        gate.write_text((ROOT / 'pam' / 'fido-prompt').read_text()
                        .replace('/etc/pam.d/fido-worker', str(worker))
                        .replace('/usr/bin/fido2-token', str(fido))
                        .replace('POLL_INTERVAL=0.25', 'POLL_INTERVAL=0.02'))
        gate.chmod(0o755)
        master, slave = pty.openpty()
        old = termios.tcgetattr(slave)
        env = os.environ.copy()
        env.update(PAM_TTY=os.ttyname(slave), PAM_USER=user)
        timers = []
        if ready_delay == 0:
            ready_flag.touch()
        elif ready_delay is not NEVER:
            timers.append(threading.Timer(ready_delay, ready_flag.touch))
        started = time.monotonic()
        proc = subprocess.Popen((str(gate), str(timeout)), env=env)
        for t in timers:
            t.start()
        if interrupt:
            wait_for_raw_mode(slave, proc, name)
            os.write(master, b'\x03')
        # The real gate (POLL_INTERVAL=0.25) gives up after `timeout` seconds.
        # Here sleeps are 12.5x shorter, so the gate must finish well within
        # its own advertised budget; +1s covers start-up. Exceeding it means
        # the gate is stuck or no longer bounded by its tick count.
        try:
            ret = proc.wait(timeout=timeout + 1)
        except subprocess.TimeoutExpired:
            proc.kill()
            raise AssertionError((name, 'gate stuck'))
        finally:
            for t in timers:
                t.cancel()
        took = time.monotonic() - started
        assert ret == expected, (name, ret, expected)
        assert termios.tcgetattr(slave) == old, (name, 'TTY not restored')
        if within is not None:
            assert took < within, (name, f'took {took:.2f}s')
        if shown is not None:
            out = read_tty(master)
            assert shown in out, (name, 'not shown', shown, out)
        os.close(master)
        os.close(slave)
        print('PASS', name)


scenario('preinserted YubiKey detected', 0, 0)
scenario('preinserted non-Yubico FIDO key detected', 0, 0, device=FEITIAN)
scenario('hotplug waits for FIDO readiness', .25, 0)
# Fallback scenarios run the full countdown; timeout 2 (8 ticks) still covers
# the per-second countdown redraw and expiry without paying for 36 ticks.
scenario('absent key falls back to password', NEVER, 1, timeout=2)
scenario('unrelated fido2-token output is not a key', 0, 1, timeout=2,
         device='fido2-token: no devices found')
scenario('Ctrl+C during key insertion falls back', NEVER, 130, True)
# No key registered for this user: pam_u2f could only refuse ("WRONG KEY"),
# so the gate skips FIDO at once, without a countdown, and says why when a
# key is plugged in.
NOTE = 'No FIDO key registered for nobody: using the password (make enroll)'
scenario('unregistered user, key in: skip at once and say why', 0, 1,
         user='nobody', shown=NOTE, within=1.5)
scenario('unregistered user, no key: skip at once, no countdown', NEVER, 1,
         user='nobody', within=1.5)
scenario('no registered-keys file: skip at once', 0, 1, mappings=None,
         user='nobody', shown=NOTE, within=1.5)
scenario('commented-out entry does not count', 0, 1,
         mappings='# nobody:KH1,PUBKEY,es256,+presence\n', user='nobody',
         shown=NOTE, within=1.5)
scenario('a user line without a credential does not count', 0, 1,
         mappings='nobody:\n', user='nobody', shown=NOTE, within=1.5)


def notice_ends_blank(mode, text):
    """A final notice (fido-prompt MODE) ends with an empty line, so what
    follows (sudo's prompt, the command's output) stands apart."""
    master, slave = pty.openpty()
    env = dict(os.environ, PAM_TTY=os.ttyname(slave))
    subprocess.run((str(ROOT / 'pam' / 'fido-prompt'), mode), env=env, timeout=5)
    out = read_tty(master)
    os.close(master)
    os.close(slave)
    assert text in out, (mode, out)
    assert out.endswith('\r\n\r\n') or out.endswith('\n\n'), (mode, repr(out[-20:]))
    print('PASS', f'notice {mode} ends with an empty line')


notice_ends_blank('accepted', 'KEY ACCEPTED')
notice_ends_blank('wrong', 'WRONG KEY')
notice_ends_blank('skipped', 'Key skipped')
