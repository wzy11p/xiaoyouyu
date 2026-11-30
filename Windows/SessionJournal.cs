using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Xiaoyouyu.Windows
{
    internal sealed class SessionJournal : IDisposable
    {
        private const string EventsName = "events.jsonl";
        private static readonly Encoding Utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private readonly string editorTitle;
        private readonly string eventsPath;
        private readonly DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(Entry));
        private readonly List<Entry> entries = new List<Entry>();
        private bool disposed;

        internal string DirectoryPath { get; }
        internal string ReviewPath { get; }

        internal SessionJournal(string root, string editorTitle)
        {
            this.editorTitle = editorTitle;
            var date = DateTimeOffset.Now.ToString("yyyy-MM-dd HH.mm.ss", CultureInfo.InvariantCulture);
            DirectoryPath = Path.Combine(Path.GetFullPath(root), $"{date} {Guid.NewGuid():N}");
            Directory.CreateDirectory(DirectoryPath);
            ReviewPath = Path.Combine(DirectoryPath, "本次回看.html");
            eventsPath = Path.Combine(DirectoryPath, EventsName);
            using (new FileStream(eventsPath, FileMode.CreateNew, FileAccess.Write)) { }
        }

        // The recorder calls Append and Dispose in order on the same writer.
        internal void Append(DateTimeOffset timestamp, string action, string detail, Point? start = null,
            Point? end = null, byte[] before = null, byte[] after = null)
        {
            if (disposed) throw new ObjectDisposedException(nameof(SessionJournal));

            int sequence = entries.Count + 1;
            var entry = new Entry
            {
                Sequence = sequence,
                Timestamp = timestamp.ToString("o", CultureInfo.InvariantCulture),
                Action = action,
                Detail = detail,
                Start = start.HasValue ? new Coordinate(start.Value) : null,
                End = end.HasValue ? new Coordinate(end.Value) : null
            };
            var prefix = sequence.ToString("D4", CultureInfo.InvariantCulture);
            var writtenFrames = new List<string>(2);
            try
            {
                entry.Before = WriteFrame(prefix + "-before.jpg", before, writtenFrames);
                entry.After = WriteFrame(prefix + "-after.jpg", after, writtenFrames);
                AppendJsonLine(entry);
            }
            catch
            {
                foreach (var path in writtenFrames) DeletePartialFile(path);
                throw;
            }
            entries.Add(entry);
        }

        private string WriteFrame(string name, byte[] bytes, List<string> writtenFrames)
        {
            if (bytes == null || bytes.Length == 0) return null;

            var path = Path.Combine(DirectoryPath, name);
            using (var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write))
            {
                writtenFrames.Add(path);
                file.Write(bytes, 0, bytes.Length);
                file.Flush(flushToDisk: true);
            }
            return name;
        }

        private void AppendJsonLine(Entry entry)
        {
            using (var payload = new MemoryStream())
            // With no pending write buffer, a failed line can be truncated at its original offset.
            using (var log = new FileStream(eventsPath, FileMode.Open, FileAccess.Write, FileShare.Read, bufferSize: 1))
            {
                serializer.WriteObject(payload, entry);
                payload.WriteByte((byte)'\n');
                payload.Position = 0;
                var offset = log.Seek(0, SeekOrigin.End);
                try
                {
                    payload.CopyTo(log);
                    log.Flush(flushToDisk: true);
                }
                catch (IOException writeError)
                {
                    try
                    {
                        log.SetLength(offset);
                    }
                    catch (IOException rollbackError)
                    {
                        throw new AggregateException("无法写入完整事件，已保存的事件仍留在记录目录。", writeError, rollbackError);
                    }
                    throw;
                }
            }
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;

            var pendingReview = ReviewPath + ".tmp";
            try
            {
                using (var writer = new StreamWriter(pendingReview, append: false, encoding: Utf8))
                    WriteReview(writer);
                File.Move(pendingReview, ReviewPath);
            }
            catch
            {
                DeletePartialFile(pendingReview);
                throw;
            }
        }

        private static void DeletePartialFile(string path)
        {
            try { File.Delete(path); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        private void WriteReview(TextWriter writer)
        {
            writer.WriteLine(ReviewHeader);
            writer.WriteLine($"<p>所选窗口　{WebUtility.HtmlEncode(editorTitle)}</p>");
            writer.WriteLine($"<p>按采集顺序查看观察到的操作和记录状态。编辑结果可对照保存的窗口画面。<br><a href=\"{EventsName}\">打开事件文件（JSONL）</a></p><main>");
            if (entries.Count == 0) writer.WriteLine("<p>本次没有保存记录。</p>");
            foreach (var entry in entries)
            {
                var time = DateTimeOffset.ParseExact(entry.Timestamp, "o", CultureInfo.InvariantCulture, DateTimeStyles.None)
                    .ToString("yyyy-MM-dd HH:mm:ss.fff zzz", CultureInfo.InvariantCulture);
                writer.WriteLine($"<article><time datetime=\"{entry.Timestamp}\">{time}</time><h2>{WebUtility.HtmlEncode(entry.Action)}</h2>");
                writer.WriteLine($"<p class=\"detail\">{WebUtility.HtmlEncode(entry.Detail)}</p>");
                if (entry.Start != null || entry.End != null)
                {
                    writer.WriteLine("<p>屏幕坐标");
                    if (entry.Start != null) writer.WriteLine($"　起点 {entry.Start}");
                    if (entry.End != null) writer.WriteLine($"　终点 {entry.End}");
                    writer.WriteLine("</p>");
                }
                if (entry.Before != null || entry.After != null)
                {
                    writer.WriteLine("<details><summary>查看窗口画面</summary><div class=\"frames\">");
                    WriteFrameLink(writer, entry.Before, "操作前");
                    WriteFrameLink(writer, entry.After, "操作后");
                    writer.WriteLine("</div></details>");
                }
                writer.WriteLine("</article>");
            }
            writer.WriteLine("</main></body></html>");
        }

        private static void WriteFrameLink(TextWriter writer, string name, string label)
        {
            if (name == null) return;
            writer.WriteLine($"<figure><figcaption>{label}</figcaption><a href=\"{name}\"><img src=\"{name}\" alt=\"{label}的窗口画面\" loading=\"lazy\"></a></figure>");
        }

        private const string ReviewHeader = @"<!doctype html>
<html lang=""zh-CN"">
<head>
<meta charset=""utf-8"">
<meta name=""viewport"" content=""width=device-width, initial-scale=1"">
<title>本次剪辑回看</title>
<style>
:root { color-scheme: light dark; }
body { max-width: 68rem; margin: 2rem auto; padding: 0 1rem; line-height: 1.55; font-family: system-ui, sans-serif; }
article { border-block-start: 1px solid GrayText; padding: 1rem 0; }
h2 { margin: .2rem 0 .5rem; font-size: 1.05rem; }
p { margin: 0 0 .75rem; overflow-wrap: anywhere; }
time { font-size: .9rem; font-variant-numeric: tabular-nums; }
summary { cursor: pointer; }
.detail { white-space: pre-wrap; }
.frames { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 20rem), 1fr)); gap: 1rem; }
figure { margin: .5rem 0 0; }
img { display: block; max-width: 100%; height: auto; }
</style>
</head><body>
<h1>本次剪辑回看</h1>";

        [DataContract]
        private sealed class Entry
        {
            [DataMember(Name = "sequence", Order = 0)] internal int Sequence { get; set; }
            [DataMember(Name = "timestamp", Order = 1)] internal string Timestamp { get; set; }
            [DataMember(Name = "kind", Order = 2)] internal string Kind { get; set; } = "observed";
            [DataMember(Name = "action", Order = 3)] internal string Action { get; set; }
            [DataMember(Name = "detail", Order = 4)] internal string Detail { get; set; }
            [DataMember(Name = "start", Order = 5)] internal Coordinate Start { get; set; }
            [DataMember(Name = "end", Order = 6)] internal Coordinate End { get; set; }
            [DataMember(Name = "before", Order = 7)] internal string Before { get; set; }
            [DataMember(Name = "after", Order = 8)] internal string After { get; set; }
        }

        [DataContract]
        private sealed class Coordinate
        {
            [DataMember(Name = "x", Order = 0)] internal int X { get; set; }
            [DataMember(Name = "y", Order = 1)] internal int Y { get; set; }

            internal Coordinate(Point point)
            {
                X = point.X;
                Y = point.Y;
            }

            public override string ToString() => FormattableString.Invariant($"({X}, {Y})");
        }

        internal static void Verify() => SessionJournalChecks.Verify();
    }

    internal static class SessionJournalChecks
    {
        internal static void Verify()
        {
            var root = Path.Combine(Path.GetTempPath(), "xiaoyouyu-journal-" + Guid.NewGuid().ToString("N"));
            try
            {
                VerifyPersistedSession(root);
            }
            finally
            {
                if (Directory.Exists(root)) Directory.Delete(root, recursive: true);
            }
        }

        private static void VerifyPersistedSession(string root)
        {
            const string title = "剪映 <样片> & 原稿";
            const string detail = "剪辑结果待核对。\n<img src=\"外部\">";
            var timestamp = new DateTimeOffset(2026, 11, 30, 9, 10, 11, TimeSpan.FromHours(8));
            var evidence = Convert.FromBase64String(
                "/9j/4AAQSkZJRgABAQAASABIAAD/wAALCAABAAEBAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQF" +
                "BgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS" +
                "0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4" +
                "eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi" +
                "4+Tl5ufo6erx8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBQMDAwUGBQUFBQYIBgYGBgYICggICAgICA" +
                "oKCgoKCgoKDAwMDAwMDg4ODg4PDw8PDw8PDw8P/90ABAAB/9oACAEBAAA/ANyv/9k=");

            string reviewPath;
            string directory;
            using (var journal = new SessionJournal(root, title))
            {
                reviewPath = journal.ReviewPath;
                directory = journal.DirectoryPath;
                journal.Append(timestamp, "拖动", detail, new Point(-4, 7), new Point(12, 18), evidence, evidence);
                Require(!File.Exists(reviewPath), "结束前不应发布未写完的回看页");
                Require(File.ReadLines(Path.Combine(directory, "events.jsonl")).Count() == 1, "事件应边记录边保存");

                var blockedImage = Path.Combine(directory, "0002-after.jpg");
                Directory.CreateDirectory(blockedImage);
                try
                {
                    journal.Append(timestamp, "测试写入失败", "", before: evidence, after: evidence);
                    throw new InvalidOperationException("图像无法写入时应把错误交给调用方");
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                Directory.Delete(blockedImage);
                Require(!File.Exists(Path.Combine(directory, "0002-before.jpg")), "失败事件应清理未登记的图像");

                journal.Append(timestamp.AddSeconds(1), "已暂停", "当前窗口状态已改变。");
            }

            var records = File.ReadLines(Path.Combine(directory, "events.jsonl")).Select(ReadRecord).ToArray();
            Require(records.Length == 2 && (int)records[0].Element("sequence") == 1 &&
                    (int)records[1].Element("sequence") == 2, "JSONL 应按记录顺序保存，每个事件各占一行");
            Require((string)records[0].Element("timestamp") == "2026-11-30T09:10:11.0000000+08:00" &&
                    (string)records[0].Element("action") == "拖动" &&
                    (string)records[0].Element("kind") == "observed" &&
                    (string)records[0].Element("detail") == detail, "JSONL 应保留观察内容、时间及原始描述");
            Require((string)records[0].Element("start")?.Element("x") == "-4" &&
                    (string)records[0].Element("end")?.Element("y") == "18" &&
                    (string)records[1].Element("action") == "已暂停" &&
                    (string)records[1].Element("after")?.Attribute("type") == "null", "坐标和无画面状态应准确");

            var html = File.ReadAllText(reviewPath);
            Require(html.Contains("剪映 &lt;样片&gt; &amp; 原稿") && html.Contains("&lt;img") &&
                    !html.Contains("<img src=\"外部\">") && html.TrimEnd().EndsWith("</body></html>", StringComparison.Ordinal),
                    "回看页应转义输入并在结束后完整发布");
            foreach (var frame in new[] { "before", "after" })
            {
                var name = (string)records[0].Element(frame);
                Require(name == "0001-" + frame + ".jpg" && html.Contains("src=\"" + name + "\"") &&
                        File.ReadAllBytes(Path.Combine(directory, name)).SequenceEqual(evidence),
                        "回看页和 JSONL 应指向会话内的原始证据图");
            }

            using (var nextSession = new SessionJournal(root, title))
                Require(nextSession.DirectoryPath != directory, "同一目录内再次开始记录应创建独立会话");
        }

        private static XElement ReadRecord(string line)
        {
            using (var reader = JsonReaderWriterFactory.CreateJsonReader(Encoding.UTF8.GetBytes(line), XmlDictionaryReaderQuotas.Max))
                return XElement.Load(reader);
        }

        private static void Require(bool condition, string message)
        {
            if (!condition) throw new InvalidOperationException(message);
        }
    }
}
