package com.friend.ios.a11y

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.accessibility.AccessibilityNodeInfo
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Bridge for the XiaoWo screen-awareness accessibility service.
 *
 * Channels: `com.omi/accessibility` (isServiceEnabled / openAccessibilitySettings /
 * snapshotScreen / tapNode / setNodeText / globalAction) and
 * `com.omi/accessibility/events` (true/false on service connect/disconnect).
 * The service itself is enabled only by the user in system settings;
 * openAccessibilitySettings jumps straight to the accessibility screen — app
 * details would not be enough. The Dart side (AccessibilityReaderService)
 * turns errors into tool results; error codes are part of that contract.
 */
class XwAccessibilityPlugin private constructor(private val context: Context) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val METHOD_CHANNEL = "com.omi/accessibility"
        private const val EVENT_CHANNEL = "com.omi/accessibility/events"

        // One engine, one event stream: the sink is a single field, not a set
        // — onCancel only ends this stream, and the service (which may signal
        // before the engine attaches) reaches it statically.
        @Volatile private var sink: EventChannel.EventSink? = null
        private val main = android.os.Handler(android.os.Looper.getMainLooper())

        fun register(context: Context, engine: FlutterEngine) {
            val plugin = XwAccessibilityPlugin(context.applicationContext)
            val messenger = engine.dartExecutor.binaryMessenger
            MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(plugin)
            EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(plugin)
        }

        /** Called by the service on connect/disconnect; emitted on the main looper. */
        @JvmStatic
        fun serviceStateChanged(connected: Boolean) {
            main.post { runCatching { sink?.success(connected) } }
        }
    }

    // Budget of the last snapshotScreen call: node ids are only stable when
    // nodeAt re-walks with the same clamped budget that minted them.
    @Volatile private var nodeBudget = XwAccessibilityService.WalkState.MAX_NODES

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        // Replay the current state so a late listener does not wait for the
        // next toggle to learn whether the service is connected.
        runCatching { events?.success(XwAccessibilityService.instance != null) }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isServiceEnabled" -> result.success(isServiceEnabled())
            "openAccessibilitySettings" -> openAccessibilitySettings(result)
            "snapshotScreen" -> snapshotScreen(call, result)
            "tapNode" -> tapNode(call, result)
            "setNodeText" -> setNodeText(call, result)
            "globalAction" -> globalAction(call, result)
            else -> result.notImplemented()
        }
    }

    private fun isServiceEnabled(): Boolean {
        val raw = Settings.Secure.getString(
            context.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        ) ?: return false
        val component = ComponentName(context, XwAccessibilityService::class.java)
        val target = component.flattenToString()
        val shortTarget = component.flattenToShortString()
        return raw.split(':').any { it == target || it == shortTarget }
    }

    private fun openAccessibilitySettings(result: MethodChannel.Result) {
        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { context.startActivity(intent) }
            .onSuccess { result.success(mapOf("ok" to true)) }
            .onFailure { result.error("settings_unavailable", it.message, null) }
    }

    private fun snapshotScreen(call: MethodCall, result: MethodChannel.Result) {
        val service = XwAccessibilityService.instance
        if (service == null) {
            // Dart passes PlatformException codes through as `reason`
            // (AccessibilityReaderService.snapshotScreen): the code
            // accessibility_disabled makes the tool surface offer the
            // settings shortcut as the next tool.
            result.error("accessibility_disabled", "The screen-awareness service is not connected", null)
            return
        }
        // Clamp once here: the snapshot and every later nodeAt walk the same
        // budget, or the same ordinal lands on a different node.
        val budget = (call.argument<Number>("maxNodes")?.toInt() ?: XwAccessibilityService.WalkState.MAX_NODES)
            .coerceIn(1, XwAccessibilityService.WalkState.MAX_NODES)
        nodeBudget = budget
        val tree = service.snapshotNodes(budget)
        if (tree == null) {
            // No readable active window: FLAG_SECURE'd or empty. Report why,
            // never fabricate an empty screen.
            result.error("no_active_window", "No readable active window (secure or empty)", null)
            return
        }
        result.success(mapOf("ok" to true) + tree)
    }

    private fun tapNode(call: MethodCall, result: MethodChannel.Result) {
        withNode(call, result, "tapNode") { node ->
            result.success(mapOf("ok" to node.performAction(AccessibilityNodeInfo.ACTION_CLICK)))
        }
    }

    private fun setNodeText(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text")
        if (text == null) {
            result.error("invalid_node", "text must be a string", null)
            return
        }
        withNode(call, result, "setNodeText") { node ->
            val args = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
            }
            result.success(mapOf("ok" to node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)))
        }
    }

    private fun withNode(
        call: MethodCall,
        result: MethodChannel.Result,
        method: String,
        body: (AccessibilityNodeInfo) -> Unit,
    ) {
        val id = call.argument<Number>("id")?.toInt()
        if (id == null) {
            result.error("invalid_node", "$method requires an int id", null)
            return
        }
        val service = XwAccessibilityService.instance
        if (service == null) {
            // Same code as snapshotScreen so the Dart tool surface routes
            // next_tool identically wherever the service is missing.
            result.error("accessibility_disabled", "The screen-awareness service is not connected", null)
            return
        }
        // Re-walk the live tree with the snapshot's budget: the id came from a
        // previous snapshot, so the node may be gone — report stale_node and
        // let the caller re-snapshot.
        val node = service.nodeAt(id, nodeBudget)
        if (node == null) {
            result.error("stale_node", "Node $id is no longer in the active window", null)
            return
        }
        try {
            body(node)
        } finally {
            if (Build.VERSION.SDK_INT < 33) runCatching { node.recycle() }
        }
    }

    private fun globalAction(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("action")
        val id = name?.let { XwA11yNodes.globalActionId(it) }
        if (id == null) {
            result.error("invalid_action", "action must be back, home or recents", null)
            return
        }
        val service = XwAccessibilityService.instance
        if (service == null) {
            result.error("accessibility_disabled", "The screen-awareness service is not connected", null)
            return
        }
        result.success(mapOf("ok" to service.performGlobalAction(id)))
    }
}
