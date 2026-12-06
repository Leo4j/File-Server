
if (-not ('SimpleFileServerV3' -as [type])) {

Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading.Tasks;

public class SimpleFileServerV3
{
    public TcpListener Listener { get; private set; }

    public SimpleFileServerV3(IPAddress address, int port)
    {
        Listener = new TcpListener(address, port);
    }

    public async Task StartAsync(string rootDirectory)
    {
        rootDirectory = Path.GetFullPath(rootDirectory);

        if (!Directory.Exists(rootDirectory))
            throw new DirectoryNotFoundException(rootDirectory);

        Listener.Start();

        Console.WriteLine("Listening on " + Listener.LocalEndpoint);
        Console.WriteLine("Serving files from: " + rootDirectory);

        try
        {
            while (true)
            {
                var client = await Listener.AcceptTcpClientAsync();
                var task = Task.Run(() => HandleClientAsync(client, rootDirectory));
            }
        }
        finally
        {
            Listener.Stop();
        }
    }

    private async Task SendHeaders(
        NetworkStream stream,
        string status,
        string contentType,
        long contentLength)
    {
        string headers =
            "HTTP/1.1 " + status + "\r\n" +
            "Content-Type: " + contentType + "\r\n" +
            "Content-Length: " + contentLength + "\r\n" +
            "Connection: close\r\n\r\n";

        byte[] data = Encoding.ASCII.GetBytes(headers);

        await stream.WriteAsync(data, 0, data.Length);
    }

    private async Task SendResponse(
        NetworkStream stream,
        string status,
        string content,
        string contentType,
        bool headOnly)
    {
        byte[] data = Encoding.UTF8.GetBytes(content);

        await SendHeaders(
            stream, status, contentType, data.LongLength);

        if (!headOnly)
            await stream.WriteAsync(data, 0, data.Length);
    }

    private bool IsSafePath(string root, string path)
    {
        string prefix =
            root.TrimEnd('\\', '/') + Path.DirectorySeparatorChar;

        if (string.Equals(root, path,
            StringComparison.OrdinalIgnoreCase))
            return true;

        if (!path.StartsWith(prefix,
            StringComparison.OrdinalIgnoreCase))
            return false;

        string relative = path.Substring(prefix.Length);
        string current = root;

        foreach (string part in relative.Split(
            Path.DirectorySeparatorChar))
        {
            current = Path.Combine(current, part);

            if (File.Exists(current) || Directory.Exists(current))
            {
                if ((File.GetAttributes(current) &
                    FileAttributes.ReparsePoint) != 0)
                    return false;
            }
        }

        return true;
    }

    private string GenerateDirectoryListing(
        string directory, string rootDirectory)
    {
        var html = new StringBuilder();

        html.Append("<!DOCTYPE html><html><head>");
        html.Append("<meta charset='utf-8'>");
        html.Append("<meta name='viewport' content='width=device-width, initial-scale=1'>");
        html.Append("<title>File Server</title>");

        html.Append("<style>");
        html.Append("body{font-family:Arial;max-width:1100px;margin:40px auto;padding:20px;background:#121212;color:#e5e5e5;}");
        html.Append("a{text-decoration:none;color:#7cb7ff;}");
        html.Append("a:hover{text-decoration:underline;}");
        html.Append("td,th{padding:14px;border-bottom:1px solid #333;text-align:left;}");
        html.Append("table{width:100%;border-collapse:collapse;}");
        html.Append("tr:hover{background:#202020;}");
        html.Append("th{color:#999;}");
        html.Append("</style></head><body>");

        html.Append("<h2>File Server</h2>");

        if (!string.Equals(directory, rootDirectory,
            StringComparison.OrdinalIgnoreCase))
        {
            html.Append("<p><a href='../'>Parent directory</a></p>");
        }

        html.Append("<table>");
        html.Append("<tr><th>Name</th><th>Size</th></tr>");

        foreach (string folder in Directory.GetDirectories(directory))
        {
            var info = new DirectoryInfo(folder);

            if ((info.Attributes &
                FileAttributes.ReparsePoint) != 0)
                continue;

            html.Append("<tr><td><a href='./");
            html.Append(Uri.EscapeDataString(info.Name));
            html.Append("/'>");
            html.Append(WebUtility.HtmlEncode(info.Name));
            html.Append("/</a></td><td>Directory</td></tr>");
        }

        foreach (string file in Directory.GetFiles(directory))
        {
            var info = new FileInfo(file);

            if ((info.Attributes &
                FileAttributes.ReparsePoint) != 0)
                continue;

            html.Append("<tr><td><a download href='./");
            html.Append(Uri.EscapeDataString(info.Name));
            html.Append("'>");
            html.Append(WebUtility.HtmlEncode(info.Name));
            html.Append("</a></td><td>");

            if (info.Length >= 1073741824L)
            {
                html.Append(
                    (info.Length / 1073741824.0).ToString("F2"));
                html.Append(" GiB");
            }
            else if (info.Length >= 1048576L)
            {
                html.Append(
                    (info.Length / 1048576.0).ToString("F2"));
                html.Append(" MiB");
            }
            else
            {
                html.Append(
                    (info.Length / 1024.0).ToString("F2"));
                html.Append(" KiB");
            }

            html.Append("</td></tr>");
        }

        html.Append("</table></body></html>");

        return html.ToString();
    }

    private async Task HandleClientAsync(
        TcpClient client, string rootDirectory)
    {
        using (client)
        {
            try
            {
                Console.WriteLine("Client connected: " +
                    client.Client.RemoteEndPoint);

                using (var stream = client.GetStream())
                using (var reader = new StreamReader(stream))
                {
                    bool responseStarted = false;
                    bool headOnly = false;
                    Exception requestError = null;

                    try
                    {
                        string request = await reader.ReadLineAsync();

                        if (String.IsNullOrWhiteSpace(request))
                            return;

                        Console.WriteLine(request);

                        string[] tokens = request.Split(' ');

                        if (tokens.Length < 3)
                        {
                            await SendResponse(
                                stream, "400 Bad Request",
                                "Bad Request", "text/plain", false);
                            return;
                        }

                        headOnly = tokens[0] == "HEAD";

                        // Consume HTTP request headers.
                        string header;

                        while (!String.IsNullOrEmpty(
                            header = await reader.ReadLineAsync()))
                        {
                        }

                        if (tokens[0] != "GET" && !headOnly)
                        {
                            await SendResponse(
                                stream, "405 Method Not Allowed",
                                "Method Not Allowed",
                                "text/plain", false);
                            return;
                        }

                        // Remove query string before URL decoding.
                        string rawUrl = tokens[1].Split('?')[0];

                        if (!rawUrl.StartsWith("/"))
                        {
                            await SendResponse(
                                stream, "400 Bad Request",
                                "Invalid URL", "text/plain", headOnly);
                            return;
                        }

                        // Decode spaces and special characters.
                        string url = Uri.UnescapeDataString(rawUrl);

                        string relativePath = url
                            .Replace("/", "\\")
                            .TrimStart('\\');

                        // Reject invalid paths and alternate data streams.
                        if (relativePath.IndexOf(':') >= 0 ||
                            relativePath.IndexOf('\0') >= 0)
                        {
                            await SendResponse(
                                stream, "403 Forbidden",
                                "Access denied", "text/plain", headOnly);
                            return;
                        }

                        string path = null;

                        try
                        {
                            path = Path.GetFullPath(
                                Path.Combine(
                                    rootDirectory, relativePath));
                        }
                        catch
                        {
                            // Invalid path.
                        }

                        // Await outside catch for PowerShell 5.1.
                        if (path == null)
                        {
                            await SendResponse(
                                stream, "400 Bad Request",
                                "Invalid path", "text/plain", headOnly);
                            return;
                        }

                        if (!IsSafePath(rootDirectory, path))
                        {
                            await SendResponse(
                                stream, "403 Forbidden",
                                "Access denied", "text/plain", headOnly);
                            return;
                        }

                        // Directory browsing.
                        if (Directory.Exists(path))
                        {
                            if (!rawUrl.EndsWith("/"))
                            {
                                if (rawUrl.IndexOf('\r') >= 0 ||
                                    rawUrl.IndexOf('\n') >= 0)
                                    return;

                                string redirect =
                                    "HTTP/1.1 301 Moved Permanently\r\n" +
                                    "Location: " + rawUrl + "/\r\n" +
                                    "Content-Length: 0\r\n" +
                                    "Connection: close\r\n\r\n";

                                byte[] response =
                                    Encoding.UTF8.GetBytes(redirect);

                                responseStarted = true;

                                await stream.WriteAsync(
                                    response, 0, response.Length);

                                return;
                            }

                            string index =
                                Path.Combine(path, "index.html");

                            if (File.Exists(index) &&
                                IsSafePath(rootDirectory, index))
                            {
                                path = index;
                            }
                            else
                            {
                                string listing =
                                    GenerateDirectoryListing(
                                        path, rootDirectory);

                                responseStarted = true;

                                await SendResponse(
                                    stream, "200 OK", listing,
                                    "text/html; charset=utf-8",
                                    headOnly);

                                return;
                            }
                        }

                        if (!File.Exists(path))
                        {
                            Console.WriteLine("File not found: " + path);

                            await SendResponse(
                                stream, "404 Not Found",
                                "File not found",
                                "text/plain", headOnly);

                            return;
                        }

                        // Stream files using a 1 MiB buffer.
                        // Supports files larger than 2 GB.
                        using (var file = new FileStream(
                            path,
                            FileMode.Open,
                            FileAccess.Read,
                            FileShare.Read,
                            1048576,
                            true))
                        {
                            string contentType =
                                Path.GetExtension(path).Equals(
                                    ".html",
                                    StringComparison.OrdinalIgnoreCase)
                                ? "text/html; charset=utf-8"
                                : "application/octet-stream";

                            responseStarted = true;

                            await SendHeaders(
                                stream,
                                "200 OK",
                                contentType,
                                file.Length);

                            if (!headOnly)
                            {
                                Console.WriteLine(
                                    "Sending: " +
                                    Path.GetFileName(path) +
                                    " (" +
                                    (file.Length / 1048576.0)
                                        .ToString("F2") +
                                    " MiB)");

                                await file.CopyToAsync(
                                    stream, 1048576);

                                await stream.FlushAsync();

                                Console.WriteLine(
                                    "Completed: " +
                                    Path.GetFileName(path));
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        requestError = ex;
                    }

                    // Return HTTP 500 if no response has started.
                    // Await remains outside catch for compatibility.
                    if (requestError != null)
                    {
                        Console.WriteLine(
                            "Request error: " + requestError);

                        if (!responseStarted)
                        {
                            await SendResponse(
                                stream,
                                "500 Internal Server Error",
                                "Unable to process request",
                                "text/plain",
                                headOnly);
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                Console.WriteLine("Client error: " + ex.Message);
            }
        }
    }
}
'@

}

function File-Server {

    param(
        [int]$Port = 8080,
        [string]$Path = (Get-Location).Path,
        [string]$BindAddress = '0.0.0.0'
    )

    $rootDirectory = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
    $address = [System.Net.IPAddress]::Parse($BindAddress)

    $server = New-Object SimpleFileServerV3 -ArgumentList $address, $Port

    try {
        $server.StartAsync($rootDirectory).GetAwaiter().GetResult()
    }
    finally {
        $server.Listener.Stop()
    }
}
