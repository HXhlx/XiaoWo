package com.friend.ios.a11y

import android.accessibilityservice.AccessibilityService
import android.graphics.Rect
import android.os.Build
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * XiaoWo screen-awareness service (droidpilot mode): onAccessibilityEvent is
 * empty on purpose — the node tree is fetched on demand via [snapshotNodes],
 * and the service config subscribes to no event types at all, so zero event
 * bandwidth is consumed.
 *
 * TalkBack coexistence: feedbackGeneric in the service config, no touch
 * exploration, no key filtering, no spoken feedback, never moves the
 * accessibility focus. Only ACTION_CLICK / ACTION_SET_TEXT on explicit nodes
 * and the three global navigation actions.
 *
 * Node ids are snapshot ordinals: walk order over the live tree, pre-order.
 * Every read (snapshotNodes, nodeAt) re-walks the tree and locates the node
 * by that ordinal again — ids are only valid between consecutive reads,
 * matching the Buddy lastNodes lifecycle. Both walks share the same descent
 * predicate (XwA11yNodes.shouldDescend) and the same node budget, so an id
 * minted by a snapshot resolves to the same node in a later nodeAt.
 */
class XwAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile private var active: XwAccessibilityService? = null

        val instance: XwAccessibilityService? get() = active
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        active = this
        XwAccessibilityPlugin.serviceStateChanged(connected = true)
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        // The user disabled the service in system settings. Never self-heal
        // back into ENABLED_ACCESSIBILITY_SERVICES (rewriting that list can
        // also turn TalkBack off).
        if (active === this) active = null
        XwAccessibilityPlugin.serviceStateChanged(connected = false)
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
    }

    /** Intentionally ignored; the tree is pulled on demand and no event types are subscribed. */
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    /**
     * Serializes rootInActiveWindow. Boring containers (no text, not
     * interactive) are flattened away; ids are pre-order walk ordinals.
     * Password nodes keep structure, text is dropped. [budget] caps the
     * walk (default 400) so a huge screen cannot flood the tool result.
     */
    fun snapshotNodes(budget: Int = WalkState.MAX_NODES): Map<String, Any>? {
        val root = rootInActiveWindow ?: return null
        // Capture before walk(): walk recycles the root along with the rest.
        val packageName = root.packageName?.toString() ?: ""
        val state = WalkState(budget)
        val nodes = walk(root, 0, state)
        return mapOf(
            "package" to packageName,
            "nodes" to nodes,
            "nodeCount" to state.visited,
            "truncated" to state.truncated,
        )
    }

    /**
     * Re-walks the live tree and returns the node whose ordinal is [ordinal].
     * The caller recycles it; ancestors of a returned node stay un-recycled.
     * [budget] must be the value the id-minting snapshot walked with, or the
     * same ordinal can land on a different node.
     */
    fun nodeAt(ordinal: Int, budget: Int = WalkState.MAX_NODES): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        val state = WalkState(budget)
        val node = locate(root, 0, ordinal, state)
        if (node == null) recycle(root)
        return node
    }

    private fun locate(
        node: AccessibilityNodeInfo,
        depth: Int,
        target: Int,
        state: WalkState,
    ): AccessibilityNodeInfo? {
        val ordinal = state.next()
        if (ordinal == target) return node
        // Same predicate as walk(): interesting nodes always open, boring
        // ones only above the last usable depth — ordinals must match.
        if (!XwA11yNodes.shouldDescend(isInteresting(node), depth, WalkState.MAX_DEPTH)) {
            recycle(node)
            return null
        }
        var match: AccessibilityNodeInfo? = null
        for (i in 0 until node.childCount) {
            if (state.visited >= state.budget) break
            val child = runCatching { node.getChild(i) }.getOrNull() ?: continue
            match = locate(child, depth + 1, target, state)
            if (match != null) break
        }
        if (match == null) recycle(node)
        return match
    }

    /** Returns the interesting serializations under [node], flattened. */
    private fun walk(node: AccessibilityNodeInfo, depth: Int, state: WalkState): List<Map<String, Any>> {
        val ordinal = state.next()
        val interesting = isInteresting(node)
        if (!XwA11yNodes.shouldDescend(interesting, depth, WalkState.MAX_DEPTH)) {
            recycle(node)
            return emptyList()
        }
        val children = childrenOf(node, depth, state)
        if (interesting) {
            val serialized = XwA11yNodes.serialize(
                ordinal = ordinal,
                className = node.className?.toString(),
                text = if (node.isPassword) null else node.text?.toString(),
                contentDescription = node.contentDescription?.toString(),
                tooltip = node.tooltipText?.toString(),
                error = node.error?.toString(),
                paneTitle = node.paneTitle?.toString(),
                viewId = node.viewIdResourceName?.toString(),
                password = node.isPassword,
                clickable = node.isClickable,
                scrollable = node.isScrollable,
                editable = node.isEditable,
                checkable = node.isCheckable,
                checked = node.isChecked,
                selected = node.isSelected,
                enabled = node.isEnabled,
                bounds = Rect().let { rect -> node.getBoundsInScreen(rect); listOf(rect.left, rect.top, rect.right, rect.bottom) },
                actions = actionIdsOf(node),
                children = children,
            )
            recycle(node)
            return listOf(serialized)
        }
        recycle(node)
        return children
    }

    private fun isInteresting(node: AccessibilityNodeInfo): Boolean = XwA11yNodes.isInteresting(
        text = node.text?.toString(),
        contentDescription = node.contentDescription?.toString(),
        tooltip = node.tooltipText?.toString(),
        error = node.error?.toString(),
        paneTitle = node.paneTitle?.toString(),
        clickable = node.isClickable,
        editable = node.isEditable,
        scrollable = node.isScrollable,
        checkable = node.isCheckable,
        longClickable = node.isLongClickable,
    )

    /**
     * getActionList() exists only from API 30; on API 29 (Android 10, our
     * minSdk) the call throws NoSuchMethodError on the main thread, so fall
     * back to the actions bitmask whose bits equal the ACTION_* constant values.
     */
    @Suppress("DEPRECATION")
    private fun actionIdsOf(node: AccessibilityNodeInfo): List<Int> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            node.actionList.mapNotNull { it.id }
        } else {
            val ids = mutableListOf<Int>()
            var bits = node.actions
            while (bits != 0) {
                val bit = Integer.lowestOneBit(bits)
                ids.add(bit)
                bits = bits xor bit
            }
            ids
        }

    private fun childrenOf(
        node: AccessibilityNodeInfo,
        depth: Int,
        state: WalkState,
    ): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        for (i in 0 until node.childCount) {
            if (state.visited >= state.budget) {
                // The budget stopped the walk with children left unseen.
                state.truncated = true
                break
            }
            val child = runCatching { node.getChild(i) }.getOrNull() ?: continue
            out.addAll(walk(child, depth + 1, state))
        }
        return out
    }

    internal class WalkState(val budget: Int) {
        var visited: Int = 0
        var truncated: Boolean = false
        fun next(): Int { val id = visited; visited = id + 1; return id }
        companion object {
            const val MAX_DEPTH = 15
            const val MAX_NODES = 400
        }
    }

    /** recycle() is a no-op on API 33+; on 29-32 it frees node caches. */
    private fun recycle(node: AccessibilityNodeInfo) {
        if (Build.VERSION.SDK_INT < 33) runCatching { node.recycle() }
    }
}
