package dev.musicsync.music_sync

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/** Decode a local file to a discard buffer. No playback or output file. */
internal object AudioAudit {
    fun check(file: File, cancel: AtomicBoolean): Boolean? {
        val extractor = MediaExtractor()
        try {
            file.inputStream().use { extractor.setDataSource(it.fd) }
            val index = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return null
            extractor.selectTrack(index)
            val format = extractor.getTrackFormat(index)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: return null
            val codec = MediaCodec.createDecoderByType(mime)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                return drain(extractor, codec, cancel)
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun drain(input: MediaExtractor, codec: MediaCodec, cancel: AtomicBoolean): Boolean? {
        val info = MediaCodec.BufferInfo()
        var ended = false
        var decoded = false
        var lastProgress = SystemClock.elapsedRealtime()
        while (!cancel.get()) {
            if (SystemClock.elapsedRealtime() - lastProgress > 10000) return null
            var fed = false
            if (!ended) {
                val index = codec.dequeueInputBuffer(2000)
                if (index >= 0) {
                    val buffer = codec.getInputBuffer(index) ?: return null
                    val size = input.readSampleData(buffer, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        ended = true
                    } else {
                        codec.queueInputBuffer(index, 0, size, input.sampleTime, 0)
                        input.advance()
                    }
                    fed = true
                }
            }
            val output = try {
                codec.dequeueOutputBuffer(info, if (fed) 0L else 5000L)
            } catch (error: MediaCodec.CodecException) {
                if (error.isRecoverable || error.isTransient) return null
                return false
            }
            if (output >= 0) {
                if (info.size > 0) decoded = true
                codec.releaseOutputBuffer(output, false)
                lastProgress = SystemClock.elapsedRealtime()
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return decoded
            }
        }
        return null
    }
}
