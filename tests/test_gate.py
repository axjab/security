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


def scenario(name, ready_delay, expected, interrupt=False, timeout=9,
             device=YUBIKEY):
    """Run the gate; `fido2-token -L` lists `device` from `ready_delay` on."""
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
        gate = d / 'fido-prompt'
        gate.write_text((ROOT / 'fido-prompt').read_text()
                        .replace('/usr/bin/fido2-token', str(fido))
                        .replace('POLL_INTERVAL=0.25', 'POLL_INTERVAL=0.02'))
        gate.chmod(0o755)
        master, slave = pty.openpty()
        old = termios.tcgetattr(slave)
        env = os.environ.copy()
        env.update(PAM_TTY=os.ttyname(slave))
        timers = []
        if ready_delay == 0:
            ready_flag.touch()
        elif ready_delay is not NEVER:
            timers.append(threading.Timer(ready_delay, ready_flag.touch))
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
        assert ret == expected, (name, ret, expected)
        assert termios.tcgetattr(slave) == old, (name, 'TTY not restored')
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
