using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace Lifeboat.Host;

/// <summary>
/// The names and paths of this process's ancestors, nearest first. The browser that started the
/// host is among them: directly on macOS and Linux, and behind a cmd.exe on Windows.
/// </summary>
internal static class ProcessAncestry
{
    public static (IReadOnlyList<string> Names, IReadOnlyList<string> Paths) Read(int maxLevels)
    {
        var names = new List<string>();
        var paths = new List<string>();
        try
        {
            var pid = Environment.ProcessId;
            for (var level = 0; level < maxLevels; level++)
            {
                var parent = ParentOf(pid);
                if (parent <= 0 || parent == pid) break;
                using var process = Process.GetProcessById(parent);
                names.Add(process.ProcessName);
                string path;
                try
                {
                    path = process.MainModule?.FileName ?? "";
                }
                catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or NotSupportedException)
                {
                    path = "";
                }
                paths.Add(path);
                pid = parent;
            }
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception or
                                      EntryPointNotFoundException or DllNotFoundException or NotSupportedException)
        {
            // Whatever was found so far is used; with nothing, the browser is taken to be Chrome.
        }
        return (names, paths);
    }

    private static int ParentOf(int pid)
    {
        if (OperatingSystem.IsWindows()) return WindowsParentOf(pid);
        // Elsewhere only this process's own parent can be asked for without reading /proc or running ps.
        return pid == Environment.ProcessId ? getppid() : 0;
    }

    [DllImport("libc", SetLastError = false)]
    private static extern int getppid();

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessBasicInformation
    {
        public IntPtr ExitStatus;
        public IntPtr PebBaseAddress;
        public IntPtr AffinityMask;
        public IntPtr BasePriority;
        public IntPtr UniqueProcessId;
        public IntPtr InheritedFromUniqueProcessId;
    }

    [DllImport("ntdll.dll")]
    private static extern int NtQueryInformationProcess(
        IntPtr processHandle, int processInformationClass, ref ProcessBasicInformation information, int length, out int returnLength);

    [SupportedOSPlatform("windows")]
    private static int WindowsParentOf(int pid)
    {
        using var process = Process.GetProcessById(pid);
        var information = new ProcessBasicInformation();
        var status = NtQueryInformationProcess(process.Handle, 0, ref information, Marshal.SizeOf<ProcessBasicInformation>(), out _);
        return status == 0 ? information.InheritedFromUniqueProcessId.ToInt32() : 0;
    }
}
