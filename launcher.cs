// rdp-keepalive launcher (Windows)
//
// Starts rdp-keepalive with no console window. A console program cannot avoid
// the window Windows creates before its own code runs, so the logon task starts
// this GUI-subsystem program instead: it has no console of its own and asks for
// the real program to be created without one.
//
//   rdp-keepalive-launcher.exe <rdp-keepalive.exe> [arguments...]
//
// The arguments after the program path are passed through unchanged.

using System;
using System.Diagnostics;
using System.IO;

internal static class Launcher
{
    private static int Main(string[] args)
    {
        if (args.Length == 0)
            return 1;

        string program = args[0];
        if (!File.Exists(program))
            return 1;

        string rest = string.Empty;
        if (args.Length > 1)
        {
            string[] tail = new string[args.Length - 1];
            Array.Copy(args, 1, tail, 0, tail.Length);
            rest = string.Join(" ", tail);
        }

        try
        {
            ProcessStartInfo start = new ProcessStartInfo(program);
            start.Arguments = rest;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WorkingDirectory = Path.GetDirectoryName(program);

            Process.Start(start);
            return 0;
        }
        catch (Exception)
        {
            return 1;
        }
    }
}
