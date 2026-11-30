using System;
using System.Collections.Concurrent;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

namespace Xiaoyouyu.Windows
{
    internal sealed class RecordingSession
    {
        private static readonly SemaphoreSlim ImageCaptureSlot = new SemaphoreSlim(1, 1);
        private readonly WindowTarget target;
        private readonly bool captureEvidence;
        private readonly SessionJournal journal;
        private readonly BlockingCollection<ObservedAction> queue = new BlockingCollection<ObservedAction>(192);
        private readonly WindowsInput input;
        private readonly Task writer;
        private int dropped;
        private volatile bool stopping;
        private Task<byte[]> pendingImage;

        internal string ReviewPath => journal.ReviewPath;
        internal bool Failed => writer.IsFaulted;

        internal RecordingSession(WindowTarget target, string outputRoot, bool captureEvidence)
        {
            this.target = target;
            this.captureEvidence = captureEvidence;
            journal = new SessionJournal(outputRoot, target.Title);
            try
            {
                input = new WindowsInput(target, Enqueue);
            }
            catch
            {
                journal.Dispose();
                queue.Dispose();
                throw;
            }
            writer = Task.Run(WriteRecords);
            RecordState("开始记录", "等待选定的剪映窗口到前台。");
        }

        internal void SetPaused(bool paused) => input.SetPaused(paused);

        internal void ResetGesture() => input.ResetGesture();

        internal void RecordState(string action, string detail) => Enqueue(new ObservedAction(action, detail: detail));

        private void Enqueue(ObservedAction action)
        {
            if (!stopping && !writer.IsFaulted && !queue.TryAdd(action)) dropped++;
        }

        internal async Task StopAsync()
        {
            if (!stopping)
            {
                stopping = true;
                input.Dispose();
                queue.CompleteAdding();
            }
            try
            {
                await writer;
            }
            finally
            {
                queue.Dispose();
            }
        }

        private void WriteRecords()
        {
            DateTimeOffset lastImage = DateTimeOffset.MinValue;
            using (journal)
            {
                foreach (var item in queue.GetConsumingEnumerable())
                {
                    var isEdit = item.Start.HasValue || item.Action.EndsWith("快捷键", StringComparison.Ordinal);
                    byte[] screenshot = null;
                    if (isEdit && captureEvidence && !stopping &&
                        item.Timestamp - lastImage >= TimeSpan.FromMilliseconds(400))
                    {
                        screenshot = TryReadEvidence();
                        lastImage = item.Timestamp;
                    }
                    journal.Append(item.Timestamp, item.Action, item.Detail, item.Start, item.End, after: screenshot);
                }
                if (dropped > 0)
                    journal.Append(DateTimeOffset.Now, "记录不完整", $"写入队列繁忙，遗漏 {dropped} 条。");
                journal.Append(DateTimeOffset.Now, "结束记录", "记录已保存到本机。");
            }
        }

        private byte[] TryReadEvidence()
        {
            if (pendingImage != null && !pendingImage.IsCompleted) return null;
            pendingImage = Task.Run(CaptureJpeg);
            // Window drawing is owned by the editor. It may hang or return after this event.
            // Retain at most one draw request and let the text writer finish independently.
            return pendingImage.Wait(180) && !stopping ? pendingImage.Result : null;
        }

        private byte[] CaptureJpeg()
        {
            if (!ImageCaptureSlot.Wait(0)) return null;
            try
            {
                if (stopping) return null;
                using var bitmap = WindowsCapture.TryCapture(target);
                if (bitmap == null) return null;
                using var bytes = new MemoryStream();
                bitmap.Save(bytes, ImageFormat.Jpeg);
                return bytes.ToArray();
            }
            catch (ExternalException) { return null; }
            catch (ArgumentException) { return null; }
            finally { ImageCaptureSlot.Release(); }
        }
    }
}
