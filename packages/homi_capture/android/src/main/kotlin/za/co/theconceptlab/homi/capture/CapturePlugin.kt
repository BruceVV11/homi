package za.co.theconceptlab.homi.capture

import android.app.Activity
import android.content.*
import android.content.pm.PackageManager
import android.graphics.*
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import androidx.core.content.FileProvider
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.*
import io.flutter.plugin.common.*
import java.io.*
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class PhotoProvider : FileProvider()

private const val SHARE = "za.co.theconceptlab.homi.REVIEW"
private const val MAX_BYTES = 12 * 1024 * 1024

class ReceiveActivity : Activity() {
    @Suppress("DEPRECATION")
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        try {
            if (intent.action != Intent.ACTION_SEND) return
            val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return
            launch.action = SHARE
            launch.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            if (intent.type == "text/plain") {
                launch.putExtra(Intent.EXTRA_TEXT, intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.take(24000)?.toString())
            } else {
                val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) ?: return
                if (uri.scheme != "content" || uri.authority == "$packageName.capture") return
                launch.setDataAndType(uri, intent.type)
                launch.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(launch)
        } catch (_: Exception) {
            // Ignore invalid external intents. No data is persisted.
        } finally { finish() }
    }
}

class CapturePlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
        PluginRegistry.ActivityResultListener, PluginRegistry.NewIntentListener {
    private lateinit var channel: MethodChannel
    private var host: ActivityPluginBinding? = null
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var operation = ""
    private var photo: File? = null
    private var shared: Intent? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "homi/capture")
        channel.setMethodCallHandler(this)
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        host = binding
        OpportunityReceiver.deliver = { ids -> channel.invokeMethod("dwell",ids) }
        binding.addActivityResultListener(this)
        binding.addOnNewIntentListener(this)
        if (binding.activity.intent.action == SHARE) onNewIntent(binding.activity.intent)
    }
    override fun onDetachedFromActivity() {
        OpportunityReceiver.deliver = null
        host?.removeActivityResultListener(this)
        host?.removeOnNewIntentListener(this)
        host = null
        shared = null
        pending?.success(null)
        pending = null
        photo?.delete()
        photo = null
    }
    override fun onDetachedFromActivityForConfigChanges() {
        host?.removeActivityResultListener(this)
        host?.removeOnNewIntentListener(this)
        host = null
    }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onNewIntent(intent: Intent): Boolean {
        if (intent.action != SHARE) return false
        shared = Intent(intent)
        intent.action = Intent.ACTION_MAIN
        intent.data = null
        intent.removeExtra(Intent.EXTRA_TEXT)
        channel.invokeMethod("incoming", null)
        return true
    }

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val activity = host?.activity ?: return result.success(null)
        try {
            when(call.method) {
                "fences" -> return OpportunityReceiver.replace(activity,call.arguments as List<*>,result)
                "canNotify" -> {
                    val manager = activity.getSystemService(android.app.NotificationManager::class.java)
                    return result.success(manager.areNotificationsEnabled() &&
                        manager.currentInterruptionFilter == android.app.NotificationManager.INTERRUPTION_FILTER_ALL)
                }
                "listen" -> {
                    val component = ComponentName(activity, ReceiveActivity::class.java)
                    val state = if (call.arguments == true) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                    if(activity.packageManager.getComponentEnabledSetting(component) != state) {
                        activity.packageManager.setComponentEnabledSetting(component,state,PackageManager.DONT_KILL_APP)
                    }
                    return result.success(shared != null)
                }
                "discard" -> {shared = null; return result.success(null)}
                "share" -> {
                    activity.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, call.arguments as String)
                    }, "Share with"))
                    return result.success(null)
                }
                "take","read","scan","photo" -> Unit
                else -> return result.notImplemented()
            }
            if (pending != null) return result.error("busy","Finish the current capture first.",null)
            if (call.method == "take") {
                val item = shared ?: return result.success(null)
                shared = null
                val text = item.getStringExtra(Intent.EXTRA_TEXT)
                if(text != null) return result.success(text.take(24000))
                return process(activity, result, "read", item.data, null)
            }
            val input = if (call.arguments == true) {
                val dir = File(activity.cacheDir,"homi-camera").apply { mkdirs() }
                dir.listFiles()?.forEach { it.delete() }
                val file = File.createTempFile("photo",".jpg",dir)
                photo = file
                val uri = FileProvider.getUriForFile(activity,activity.packageName + ".capture",file)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT,uri)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else Intent(Intent.ACTION_GET_CONTENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                if(call.method == "read") {
                    type = "*/*"
                    putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*","application/pdf"))
                }
            }
            pending = result
            operation = call.method
            activity.startActivityForResult(input,31607)
        } catch (_: Exception) {
            if(pending == result)pending = null
            photo?.delete()
            photo = null
            result.error("capture","No compatible app is available.",null)
        }
    }
    override fun onActivityResult(code: Int, status: Int, data: Intent?): Boolean {
        if (code != 31607) return false
        val file = photo
        val callback = pending ?: return false
        pending = null
        photo = null
        val activity = host?.activity
        if(status != Activity.RESULT_OK || activity == null) {
            file?.delete()
            callback.success(null)
        } else process(activity,callback,operation,data?.data,file)
        return true
    }

    private fun process(activity: Activity,result: MethodChannel.Result,mode: String,uri: Uri?,photoFile: File?) {
        worker.execute {
            var copy: File? = null
            try {
                val file = photoFile ?: run {
                    require(uri?.scheme == "content" && uri.authority != activity.packageName+".capture")
                    val temp = File.createTempFile("review",".bin",activity.cacheDir)
                    copy = temp
                    activity.contentResolver.openInputStream(requireNotNull(uri))!!.use { input ->
                        temp.outputStream().use { out ->
                            val buffer = ByteArray(32768)
                            var total = 0
                            while(true){
                                val n=input.read(buffer)
                                if(n<0)break
                                total+=n
                                require(total<=MAX_BYTES)
                                out.write(buffer,0,n)
                            }
                        }
                    }
                    temp
                }
                require(file.length() in 1L..MAX_BYTES.toLong())
                val signature = ByteArray(5)
                file.inputStream().use { it.read(signature) }
                val value = if (mode=="read" && String(signature)=="%PDF-") {
                    PdfRenderer(ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY)).use { pdf ->
                        require(pdf.pageCount in 1..5)
                        (0 until pdf.pageCount).joinToString("\n") { i ->
                            pdf.openPage(i).use { page ->
                                val scale = 2000.0/maxOf(page.width,page.height)
                                val bitmap=Bitmap.createBitmap((page.width*scale).toInt(),(page.height*scale).toInt(),Bitmap.Config.ARGB_8888)
                                bitmap.eraseColor(Color.WHITE)
                                page.render(bitmap,null,null,PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                recognize(bitmap,"read") as String
                            }
                        }.take(24000)
                    }
                } else {
                    val options = BitmapFactory.Options().apply { inJustDecodeBounds=true }
                    BitmapFactory.decodeFile(file.path,options)
                    require(options.outWidth>0 && options.outHeight>0 && options.outWidth.toLong()*options.outHeight<=64000000)
                    options.inJustDecodeBounds=false
                    val size=if(mode=="photo")1280 else 2400
                    while(maxOf(options.outHeight,options.outWidth)/options.inSampleSize.coerceAtLeast(1)>size){
                        options.inSampleSize=options.inSampleSize.coerceAtLeast(1)*2
                    }
                    var bitmap=BitmapFactory.decodeFile(file.path,options) ?: error("Unsupported image")
                    val angle = runCatching { android.media.ExifInterface(file.path).getAttributeInt("Orientation",1) }.getOrDefault(1)
                    val degrees=when(angle){6->90f;3->180f;8->270f;else->0f}
                    if(degrees!=0f)bitmap=Bitmap.createBitmap(bitmap,0,0,bitmap.width,bitmap.height,Matrix().apply{postRotate(degrees)},true)
                    recognize(bitmap,mode)
                }
                activity.runOnUiThread { result.success(value) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.error("unreadable","Use a clear image or a PDF up to 5 pages and 12 MB.",null) }
            } finally {
                copy?.delete()
                photoFile?.delete()
            }
        }
    }

    private fun recognize(bitmap: Bitmap,mode: String): Any = try {
        val image=InputImage.fromBitmap(bitmap,0)
        when(mode){
            "photo" -> ByteArrayOutputStream().apply {bitmap.compress(Bitmap.CompressFormat.JPEG,80,this)}.toByteArray()
            "scan" -> BarcodeScanning.getClient().use { scanner ->
                Tasks.await(scanner.process(image),20,TimeUnit.SECONDS).firstOrNull {it.rawValue?.matches(Regex("[0-9]{8,14}"))==true}?.rawValue ?: ""
            }
            else -> TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).use { reader ->
                Tasks.await(reader.process(image),20,TimeUnit.SECONDS).text.take(24000)
            }
        }
    } finally {bitmap.recycle()}
}
