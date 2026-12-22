"""pytest plugin: lets the organizer tests make "old" files on Windows.

The tests make a file and set its "modified" time back with os.utime(). On Windows the
organizer also looks at the "created" time, which os.utime() cannot set. So every new test
file counted as "changed less than a minute ago" and was skipped.
This plugin makes os.utime() set the "created" time too. It does nothing on other systems.

Use:  python -m pytest -p windows_file_times organizer/tests   (with PYTHONPATH=tests)
"""
import os
import time

if os.name == "nt":
    import ctypes
    from ctypes import wintypes

    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _kernel32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                                      wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    _kernel32.CreateFileW.restype = wintypes.HANDLE
    _kernel32.SetFileTime.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 3
    _kernel32.SetFileTime.restype = wintypes.BOOL
    _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    _INVALID_HANDLE = wintypes.HANDLE(-1).value
    _real_utime = os.utime

    def _set_created(path, seconds):
        ticks = int((seconds + 11644473600) * 10_000_000)  # 100 ns steps since 1601
        created = wintypes.FILETIME(ticks & 0xFFFFFFFF, ticks >> 32)
        # 0x100 = write attributes, 7 = share all, 3 = open existing, 0x02000000 = also folders
        handle = _kernel32.CreateFileW(os.fspath(path), 0x100, 7, None, 3, 0x02000000, None)
        if handle == _INVALID_HANDLE:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            if not _kernel32.SetFileTime(handle, ctypes.byref(created), None, None):
                raise ctypes.WinError(ctypes.get_last_error())
        finally:
            _kernel32.CloseHandle(handle)

    def _utime(path, times=None, **kwargs):
        _real_utime(path, times, **kwargs)
        _set_created(path, times[1] if times else time.time())

    os.utime = _utime
