using System;
using System.Diagnostics;
using System.IO;
using System.Net.Sockets;

namespace StremioMihonLauncher
{
    static class Program
    {
        static bool IsPortOpen(string host, int port, int timeoutMs = 250)
        {
            try
            {
                using (var client = new TcpClient())
                {
                    var result = client.BeginConnect(host, port, null, null);
                    bool success = result.AsyncWaitHandle.WaitOne(timeoutMs);
                    if (!success) return false;
                    client.EndConnect(result);
                    return true;
                }
            }
            catch
            {
                return false;
            }
        }

        [STAThread]
        static void Main(string[] args)
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string stremioDir = Path.Combine(localAppData, "Programs", "Stremio");
            string stremioShell = Path.Combine(stremioDir, "stremio-shell-ng.exe");

            string currentDir = AppDomain.CurrentDomain.BaseDirectory;

            // Search for http_server.js in common locations (current, parent, stremio-web subfolder)
            string[] possibleServerPaths = new string[]
            {
                Path.Combine(currentDir, "http_server.js"),
                Path.Combine(currentDir, "..", "http_server.js"),
                Path.Combine(currentDir, "stremio-web", "http_server.js")
            };

            string httpServerScript = null;
            foreach (var path in possibleServerPaths)
            {
                if (File.Exists(path))
                {
                    httpServerScript = Path.GetFullPath(path);
                    break;
                }
            }

            if (!File.Exists(stremioShell))
            {
                return;
            }

            // 1. Ensure custom WebUI server is running on port 8080
            if (!IsPortOpen("127.0.0.1", 8080, 200) && httpServerScript != null)
            {
                string nodeExe = "node.exe";
                string programFilesNode = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "node.exe");
                if (File.Exists(programFilesNode))
                {
                    nodeExe = programFilesNode;
                }

                ProcessStartInfo webPsi = new ProcessStartInfo
                {
                    FileName = nodeExe,
                    Arguments = "\"" + httpServerScript + "\"",
                    WorkingDirectory = Path.GetDirectoryName(httpServerScript),
                    CreateNoWindow = true,
                    UseShellExecute = false,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                try
                {
                    Process.Start(webPsi);
                    // Wait briefly for the local WebUI server to bind port 8080 on cold start
                    for (int i = 0; i < 40; i++)
                    {
                        if (IsPortOpen("127.0.0.1", 8080, 50)) break;
                        System.Threading.Thread.Sleep(50);
                    }
                }
                catch { }
            }

            // 2. Close old shell and runtime instances if any are hanging (ensures clean NO_CORS inheritance)
            foreach (string procName in new[] { "stremio-shell-ng", "stremio-runtime" })
            {
                try
                {
                    var procs = Process.GetProcessesByName(procName);
                    foreach (var proc in procs)
                    {
                        proc.Kill();
                        proc.WaitForExit(500);
                    }
                }
                catch { }
            }

            // 3. Launch native Stremio desktop shell with WebUI URL override and NO_CORS inherited by server.js
            string webUiUrl = "http://localhost:8080/?streamingServerUrl=http%3A%2F%2F127.0.0.1%3A11470%2F";
            ProcessStartInfo shellPsi = new ProcessStartInfo
            {
                FileName = stremioShell,
                Arguments = "--webui-url=" + webUiUrl,
                WorkingDirectory = stremioDir,
                UseShellExecute = false
            };
            shellPsi.EnvironmentVariables["WEBUI_URL"] = webUiUrl;
            shellPsi.EnvironmentVariables["NO_CORS"] = "1";

            try
            {
                Process.Start(shellPsi);
            }
            catch
            {
                try
                {
                    Process.Start(new ProcessStartInfo
                    {
                        FileName = stremioShell,
                        Arguments = "--webui-url=" + webUiUrl,
                        WorkingDirectory = stremioDir,
                        UseShellExecute = true
                    });
                }
                catch { }
            }
        }
    }
}
