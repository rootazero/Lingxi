function Remove-LingxiReleasedDll([string]$Path) {
    if (-not ('LingxiRetiredFile' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class LingxiRetiredFile {
    [DllImport("kernel32", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
    static extern SafeFileHandle CreateFileW(string path, uint access, uint sharing, IntPtr security,
        uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32", SetLastError=true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle file, int kind, ref int disposition, uint size);

    public static bool Remove(string path) {
        // Request GENERIC_WRITE as well as DELETE: an executable image denies a write open.
        // Keep exclusive access through FileDispositionInfo, not a second path-based open.
        using (var file = CreateFileW(path, 0x40010000, 0, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero)) {
            if (file.IsInvalid) {
                int error = Marshal.GetLastWin32Error();
                if (error == 2 || error == 3) return true;
                if (error == 5 || error == 32 || error == 33 || error == 1224) return false;
                throw new Win32Exception(error);
            }
            int delete = 1;
            if (SetFileInformationByHandle(file, 4, ref delete, 4)) return true;
            int dispositionError = Marshal.GetLastWin32Error();
            if (dispositionError == 5 || dispositionError == 32 || dispositionError == 1224) return false;
            throw new Win32Exception(dispositionError);
        }
    }
}
'@
    }
    [LingxiRetiredFile]::Remove($Path)
}
