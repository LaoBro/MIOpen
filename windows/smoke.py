#!/usr/bin/env python3
"""Minimal smoke test for the MIOpen Windows port.

Levels, each optional and independent:

  L0  MIOpen.dll loads (import table resolves) and miopenGetVersion() answers 2.20.0
  L1  hipGetDeviceCount() sees a GPU and miopenCreate()/miopenDestroy() succeed
  L2  (--torch) one conv2d forward+backward compared against CPU

Usage:
  python windows\\smoke.py --prefix D:\\miopen
  python windows\\smoke.py --prefix D:\\miopen --hip-dll C:\\path\\amdhip64.dll --torch

MIOpen.dll imports amdhip64.dll (HIP runtime), hiprtc0507.dll, amd_comgr.dll and
rocblas.dll. The HIP SDK ships the last three but *not* amdhip64.dll -- that one
comes with the driver / the ROCm HIP runtime package -- so if the GPU is not
visible, point --hip-dll (or MIOPEN_HIP_DLL) at the amdhip64.dll that your torch
build uses.

Exit code 0 only if every requested level passed.
"""
import argparse
import ctypes
import os
import sys
import tempfile


def prepend_path(dirs):
    dirs = [d for d in dirs if d and os.path.isdir(d)]
    # ctypes.CDLL() ends up in plain LoadLibraryW, which resolves dependent
    # modules through PATH (add_dll_directory only affects LoadLibraryEx), so
    # PATH has to be extended *before* loading MIOpen.dll.
    os.environ['PATH'] = os.pathsep.join(dirs + [os.environ.get('PATH', '')])
    for d in dirs:
        try:
            os.add_dll_directory(d)
        except (AttributeError, OSError):
            pass
    return dirs


def load_first(label, candidates):
    last = None
    for c in candidates:
        if c is None:
            continue
        try:
            return ctypes.CDLL(c)
        except OSError as exc:
            last = exc
    raise SystemExit('cannot load %s (last error: %s)' % (label, last))


def find_hip(args, prefix, rocm):
    cands = []
    if args.hip_dll:
        cands.append(args.hip_dll)
    for d in (os.path.join(prefix, 'bin'), os.path.join(rocm, 'bin'), os.environ.get('HIP_PATH')):
        if d:
            cands.append(os.path.join(d, 'amdhip64.dll'))
    cands.append('amdhip64.dll')  # driver-installed copy, resolved by PATH/System32
    return load_first('amdhip64.dll (use --hip-dll)', cands)


def level0(miopen):
    major, minor, patch_ = ctypes.c_int(), ctypes.c_int(), ctypes.c_int()
    status = miopen.miopenGetVersion(ctypes.byref(major), ctypes.byref(minor), ctypes.byref(patch_))
    if status != 0:
        return False, 'miopenGetVersion -> %d' % status
    version = '%d.%d.%d' % (major.value, minor.value, patch_.value)
    if version != '2.20.0':
        return False, 'unexpected version %s (expected 2.20.0)' % version
    return True, 'MIOpen %s' % version


def level1(miopen, hip):
    count = ctypes.c_int(0)
    status = hip.hipGetDeviceCount(ctypes.byref(count))
    if status != 0 or count.value < 1:
        return False, 'hipGetDeviceCount -> %d, count=%d' % (status, count.value)

    handle = ctypes.c_void_p()
    status = miopen.miopenCreate(ctypes.byref(handle))
    if status != 0:
        return False, 'miopenCreate -> %d' % status
    status_destroy = miopen.miopenDestroy(handle)
    if status_destroy != 0:
        return False, 'miopenDestroy -> %d' % status_destroy
    return True, '%d HIP device(s), handle create/destroy ok' % count.value


def level2():
    try:
        import torch
        import torch.nn.functional as F
    except Exception as exc:  # noqa: BLE001
        return False, 'torch not importable: %s' % exc

    if not torch.cuda.is_available():
        return False, 'torch sees no GPU'

    torch.manual_seed(0)
    x = torch.randn(4, 8, 32, 32, device='cuda', requires_grad=True)
    w = torch.randn(16, 8, 3, 3, device='cuda', requires_grad=True)
    xc = x.detach().cpu().requires_grad_(True)
    wc = w.detach().cpu().requires_grad_(True)
    yc = F.conv2d(xc, wc, padding=1)
    yc.sum().backward()

    y = F.conv2d(x, w, padding=1)
    y.sum().backward()

    fwd = (y.detach().cpu() - yc.detach()).abs().max().item()
    dx = (x.grad.cpu() - xc.grad).abs().max().item()
    dw = (w.grad.cpu() - wc.grad).abs().max().item()
    name = torch.cuda.get_device_properties(0).name
    detail = 'torch %s on %s | fwd %.2e dx %.2e dW %.2e' % (torch.__version__, name, fwd, dx, dw)
    # fp32 conv on gfx906 lands around 1e-6..1e-5 forward and 1e-4 backward;
    # anything at 1e-2 means the kernel or the routing is wrong.
    ok = fwd < 5e-5 and dx < 1e-3 and dw < 1e-2
    return ok, detail


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument('--prefix', default=os.environ.get('MIOPEN_PREFIX',
                                                       os.path.join(os.path.dirname(here), 'build-out', 'install')))
    ap.add_argument('--rocm', default=os.environ.get('ROCM_PATH', r'C:\Program Files\AMD\ROCm\5.7'))
    ap.add_argument('--hip-dll', default=os.environ.get('MIOPEN_HIP_DLL'),
                    help='explicit amdhip64.dll; defaults to the prefix/ROCm/HIP_PATH/System32 search')
    ap.add_argument('--torch', action='store_true', help='also run the conv2d forward/backward level')
    ap.add_argument('--skip-l1', action='store_true', help='stop after loading the DLL (no GPU access)')
    args = ap.parse_args()

    prepend_path([os.path.join(args.prefix, 'bin'), os.path.join(args.rocm, 'bin')])

    # db_path.cpp reads these at first use; without them MIOpen reports
    # miopenStatusNotImplemented for every conv ("if you passed in a
    # non-contiguous input"), which sends you looking in the wrong place.
    os.environ.setdefault('MIOPEN_SYSTEM_DB_PATH', os.path.join(args.prefix, 'share', 'miopen', 'db'))
    user_db = os.environ.get('MIOPEN_USER_DB_PATH') or os.path.join(tempfile.gettempdir(), 'miopen-user-db')
    os.environ['MIOPEN_USER_DB_PATH'] = user_db
    os.makedirs(user_db, exist_ok=True)

    hip = None
    if not args.skip_l1:
        hip = find_hip(args, args.prefix, args.rocm)
        if args.hip_dll or os.path.sep in getattr(hip, '_name', ''):
            prepend_path([os.path.dirname(os.path.abspath(hip._name))])

    miopen = load_first('MIOpen.dll', [os.path.join(args.prefix, 'bin', 'MIOpen.dll'), 'MIOpen.dll'])

    failures = 0
    ok, detail = level0(miopen)
    print('%-3s %-4s %s' % ('L0', 'PASS' if ok else 'FAIL', detail), flush=True)
    failures += 0 if ok else 1

    if hip is not None:
        ok, detail = level1(miopen, hip)
        print('%-3s %-4s %s' % ('L1', 'PASS' if ok else 'FAIL', detail), flush=True)
        failures += 0 if ok else 1

    if args.torch:
        ok, detail = level2()
        print('%-3s %-4s %s' % ('L2', 'PASS' if ok else 'FAIL', detail), flush=True)
        failures += 0 if ok else 1

    print('SMOKE_%s' % ('PASS' if failures == 0 else 'FAIL'), flush=True)
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
