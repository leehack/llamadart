package com.leehack.llamadart_model_store

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** The channels behind `PlatformBackgroundTransferExecutor`. */
class LlamadartModelStorePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {
    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private val listener: (Map<String, Any?>) -> Unit = { status ->
        main.post { sink?.success(status) }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "llamadart_model_store/transfers")
        methods.setMethodCallHandler(this)
        events = EventChannel(binding.binaryMessenger, "llamadart_model_store/transfer_events")
        events.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        onCancel(null)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        if (transfersSupported()) transferCenter(context).addListener(listener)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        if (transfersSupported()) transferCenter(context).removeListener(listener)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "isSupported") {
            result.success(transfersSupported())
            return
        }
        if (!transfersSupported()) {
            result.error("unsupported", "Background transfers need Android 14.", null)
            return
        }
        try {
            val center = transferCenter(context)
            when (call.method) {
                "start" -> {
                    center.start(
                        id = call.argument("id")!!,
                        url = call.argument("url")!!,
                        fileName = call.argument("fileName")!!,
                        bearerToken = call.argument("bearerToken"),
                        headers = call.argument("headers") ?: emptyMap(),
                        unmetered = call.argument("unmetered") ?: false,
                    )
                    result.success(null)
                }
                "statuses" -> result.success(center.statuses())
                "cancel" -> {
                    center.cancel(call.argument("id")!!)
                    result.success(null)
                }
                "discard" -> {
                    center.discard(call.argument("id")!!)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: TransferException) {
            result.error(error.code, error.message, null)
        } catch (error: Exception) {
            // Only the type: a message can hold the URL.
            result.error("failed", error.javaClass.simpleName, null)
        }
    }
}
