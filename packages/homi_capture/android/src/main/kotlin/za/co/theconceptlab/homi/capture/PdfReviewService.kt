package za.co.theconceptlab.homi.capture

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.*
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FilterInputStream
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

private const val MAX_SIDE = 2000
private const val MAX_PAGES = 5
private const val PAGE_TIMEOUT_MS = 20000

/** The isolated process receives only a read-only file descriptor and a pipe.
 * Never pass a source URI, database, model, token or activity into this service. */
class PdfReviewService : Service() {
    private val worker = Executors.newSingleThreadExecutor()

    @Suppress("DEPRECATION")
    private val endpoint = Messenger(Handler(Looper.getMainLooper()) { message ->
        val source = message.data.getParcelable<ParcelFileDescriptor>("pdf")
        val destination = message.data.getParcelable<ParcelFileDescriptor>("pixels")
        if (source == null || destination == null) {
            source?.close()
            destination?.close()
        } else worker.execute {
            // Closing the pipe on any failure rejects the entire import.
            runCatching {
                source.use {
                    DataOutputStream(ParcelFileDescriptor.AutoCloseOutputStream(destination)).use { out ->
                        PdfRenderer(source).use { pdf ->
                            require(pdf.pageCount in 1..MAX_PAGES)
                            out.writeInt(pdf.pageCount)
                            for (i in 0 until pdf.pageCount) {
                                pdf.openPage(i).use { page ->
                                    require(page.width > 0 && page.height > 0)
                                    val scale = MAX_SIDE.toDouble() / maxOf(page.width, page.height)
                                    val w = (page.width * scale).toInt().coerceIn(1, MAX_SIDE)
                                    val h = (page.height * scale).toInt().coerceIn(1, MAX_SIDE)
                                    val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                                    try {
                                        bitmap.eraseColor(Color.WHITE)
                                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                        val pixels = ByteBuffer.allocate(bitmap.byteCount)
                                        bitmap.copyPixelsToBuffer(pixels)
                                        out.writeInt(w)
                                        out.writeInt(h)
                                        out.write(pixels.array())
                                    } finally {
                                        bitmap.recycle()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        true
    })

    override fun onBind(intent: Intent): IBinder = endpoint.binder
    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }
}

// The main process decodes only bounded raw pixels, never PDF bytes. A parser
// crash or an incomplete or slow page must not block subsequent captures.
private class PagePipe(descriptor: ParcelFileDescriptor) :
    FilterInputStream(ParcelFileDescriptor.AutoCloseInputStream(descriptor)) {
    private val poll = StructPollfd().apply {
        this.fd = descriptor.fileDescriptor
        events = OsConstants.POLLIN.toShort()
    }
    private var deadline = 0L
    fun begin() { deadline = SystemClock.elapsedRealtime() + PAGE_TIMEOUT_MS }
    private fun ready() {
        val remaining = deadline - SystemClock.elapsedRealtime()
        check(remaining > 0 && Os.poll(arrayOf(poll), remaining.toInt()) > 0)
    }
    override fun read(): Int {
        ready()
        return super.read()
    }
    override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        ready()
        return super.read(bytes, offset, length)
    }
}

internal fun readPdf(context: Context, file: File, recognize: (Bitmap) -> String): String {
    val ready = ArrayBlockingQueue<IBinder>(1)
    val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) { ready.offer(binder) }
        override fun onServiceDisconnected(name: ComponentName) {}
    }
    check(context.bindService(Intent(context, PdfReviewService::class.java), connection, Context.BIND_AUTO_CREATE))
    try {
        val endpoint = Messenger(checkNotNull(ready.poll(10, TimeUnit.SECONDS)))
        val (reader, writer) = ParcelFileDescriptor.createPipe()
        PagePipe(reader).use { pipe ->
            writer.use {
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { document ->
                    endpoint.send(Message.obtain().apply {
                        data = Bundle().apply {
                            putParcelable("pdf", document)
                            putParcelable("pixels", writer)
                        }
                    })
                }
            }
            val input = DataInputStream(pipe)
            pipe.begin()
            val count = input.readInt()
            require(count in 1..MAX_PAGES)
            return (0 until count).joinToString("\n") {
                pipe.begin()
                val w = input.readInt()
                val h = input.readInt()
                require(w in 1..MAX_SIDE && h in 1..MAX_SIDE)
                val bytes = ByteArray(w * h * 4)
                input.readFully(bytes)
                val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(bytes))
                recognize(bitmap)
            }.take(24000)
        }
    } finally {
        context.unbindService(connection)
    }
}
