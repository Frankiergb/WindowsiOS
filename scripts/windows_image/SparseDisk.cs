using System;
using System.IO;
using System.Text;

namespace WindowsIOS
{
    public static class SparseDisk
    {
        // host/hvsparse.h defines the format consumed by Windows iOS.
        private const int ChunkSize = 8 * 1024 * 1024;

        public static void Pack(string rawPath, string packedPath)
        {
            byte[] buffer = new byte[ChunkSize];
            using (FileStream raw = File.OpenRead(rawPath))
            using (FileStream packed = new FileStream(packedPath, FileMode.CreateNew))
            using (BinaryWriter writer = new BinaryWriter(packed))
            {
                writer.Write(Encoding.ASCII.GetBytes("HVSPARSE"));
                writer.Write((ulong)raw.Length);

                while (raw.Position < raw.Length)
                {
                    long offset = raw.Position;
                    int length = (int)Math.Min(buffer.Length, raw.Length - offset);
                    int bytesRead = 0;
                    while (bytesRead < length)
                    {
                        int count = raw.Read(buffer, bytesRead, length - bytesRead);
                        if (count == 0)
                            throw new EndOfStreamException(rawPath);
                        bytesRead += count;
                    }

                    if (!HasData(buffer, length))
                        continue;

                    writer.Write((ulong)offset);
                    writer.Write((ulong)length);
                    writer.Write(buffer, 0, length);
                }

                writer.Write(0UL);
                writer.Write(0UL);
                writer.Flush();
                packed.Flush(true);
            }
        }

        private static bool HasData(byte[] buffer, int length)
        {
            for (int i = 0; i < length; i++)
            {
                if (buffer[i] != 0)
                    return true;
            }
            return false;
        }
    }
}
