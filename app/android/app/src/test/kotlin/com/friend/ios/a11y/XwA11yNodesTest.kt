package com.friend.ios.a11y

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class XwA11yNodesTest {
    private fun interesting(
        text: String? = null,
        desc: String? = null,
        tooltip: String? = null,
        error: String? = null,
        paneTitle: String? = null,
        clickable: Boolean = false,
        editable: Boolean = false,
        scrollable: Boolean = false,
        checkable: Boolean = false,
        longClickable: Boolean = false,
    ) = XwA11yNodes.isInteresting(text, desc, tooltip, error, paneTitle, clickable, editable, scrollable, checkable, longClickable)

    private fun serialize(
        ordinal: Int = 0,
        className: String? = null,
        text: String? = null,
        contentDescription: String? = null,
        tooltip: String? = null,
        error: String? = null,
        paneTitle: String? = null,
        viewId: String? = null,
        password: Boolean = false,
        clickable: Boolean = false,
        scrollable: Boolean = false,
        editable: Boolean = false,
        checkable: Boolean = false,
        checked: Boolean = false,
        selected: Boolean = false,
        enabled: Boolean = true,
        bounds: List<Int> = listOf(0, 0, 0, 0),
        actions: List<Int> = emptyList(),
        children: List<Map<String, Any>> = emptyList(),
    ) = XwA11yNodes.serialize(
        ordinal, className, text, contentDescription, tooltip, error, paneTitle, viewId,
        password, clickable, scrollable, editable, checkable, checked, selected, enabled,
        bounds, actions, children,
    )

    @Test fun `boring container nodes are dropped`() {
        assertFalse(interesting())
        assertFalse(interesting(text = "", desc = ""))
    }

    @Test fun `any text-bearing or semantic field makes a node interesting`() {
        assertTrue(interesting(text = "登录"))
        assertTrue(interesting(desc = "发送"))
        assertTrue(interesting(tooltip = "更多"))
        assertTrue(interesting(error = "密码错误"))
        assertTrue(interesting(paneTitle = "设置"))
    }

    @Test fun `any interaction affordance makes a node interesting`() {
        assertTrue(interesting(clickable = true))
        assertTrue(interesting(editable = true))
        assertTrue(interesting(scrollable = true))
        assertTrue(interesting(checkable = true))
        assertTrue(interesting(longClickable = true))
    }

    @Test fun `descent predicate is shared by snapshot walk and nodeAt locate`() {
        // Interesting nodes always open, whatever the depth.
        for (depth in 0 until 15) {
            assertTrue(XwA11yNodes.shouldDescend(interesting = true, depth = depth, maxDepth = 15))
        }
        // Boring containers open only above the last usable depth...
        assertTrue(XwA11yNodes.shouldDescend(interesting = false, depth = 13, maxDepth = 15))
        assertTrue(XwA11yNodes.shouldDescend(interesting = false, depth = 0, maxDepth = 15))
        // ...and stop at depth == maxDepth - 1, the same cutoff in both walks.
        assertFalse(XwA11yNodes.shouldDescend(interesting = false, depth = 14, maxDepth = 15))
        assertFalse(XwA11yNodes.shouldDescend(interesting = false, depth = 15, maxDepth = 15))
    }

    @Test fun `snapshot keeps password structure and drops the text`() {
        val node = serialize(
            ordinal = 3, className = "android.widget.EditText", text = null,
            viewId = "com.example:id/pin", password = true, editable = true,
            bounds = listOf(0, 100, 200, 164), actions = listOf(16, 2097152),
        )
        assertEquals(3, node["id"])
        assertEquals("", node["text"])
        assertEquals(true, node["password"])
        assertEquals(true, node["editable"])
        assertEquals(listOf(0, 100, 200, 164), node["bounds"])
        assertEquals(listOf("click", "set_text"), node["actionIds"])
        assertFalse(node.containsKey("children"))
    }

    @Test fun `serialize outputs the semantic fields the interesting filter keys on`() {
        val node = serialize(
            ordinal = 7, className = "android.widget.TextView", text = "密码错误",
            tooltip = "提示", error = "错误", paneTitle = "设置",
        )
        assertEquals("提示", node["tooltip"])
        assertEquals("错误", node["error"])
        assertEquals("设置", node["paneTitle"])
        // Nullable fields serialize as empty strings, never null.
        assertEquals("", serialize(tooltip = null, error = null, paneTitle = null)["tooltip"])
    }

    @Test fun `action names match the AOSP AccessibilityNodeInfo int constants`() {
        // Low bits every clickable/editable surface shows.
        assertEquals("focus", XwA11yNodes.actionName(1))
        assertEquals("clear_focus", XwA11yNodes.actionName(2))
        assertEquals("select", XwA11yNodes.actionName(4))
        assertEquals("clear_selection", XwA11yNodes.actionName(8))
        assertEquals("click", XwA11yNodes.actionName(16))
        assertEquals("long_click", XwA11yNodes.actionName(32))
        assertEquals("accessibility_focus", XwA11yNodes.actionName(64))
        assertEquals("clear_accessibility_focus", XwA11yNodes.actionName(128))
        // 256/512 are movement granularity, NOT set_text/scroll_forward.
        assertEquals("next_at_movement_granularity", XwA11yNodes.actionName(256))
        assertEquals("previous_at_movement_granularity", XwA11yNodes.actionName(512))
        assertEquals("next_html_element", XwA11yNodes.actionName(1024))
        assertEquals("previous_html_element", XwA11yNodes.actionName(2048))
        assertEquals("scroll_forward", XwA11yNodes.actionName(4096))
        assertEquals("scroll_backward", XwA11yNodes.actionName(8192))
        // High bits: copy=0x4000, paste=0x8000, cut=0x10000, set_text=0x200000.
        assertEquals("copy", XwA11yNodes.actionName(16384))
        assertEquals("paste", XwA11yNodes.actionName(32768))
        assertEquals("cut", XwA11yNodes.actionName(65536))
        assertEquals("set_selection", XwA11yNodes.actionName(131072))
        assertEquals("expand", XwA11yNodes.actionName(262144))
        assertEquals("collapse", XwA11yNodes.actionName(524288))
        assertEquals("dismiss", XwA11yNodes.actionName(1048576))
        assertEquals("set_text", XwA11yNodes.actionName(2097152))
        // Unknown bits fall back instead of being misnamed.
        assertEquals("action_4194304", XwA11yNodes.actionName(4194304))
    }

    @Test fun `children are attached only when non-empty`() {
        val child = serialize(
            ordinal = 1, className = "android.widget.TextView", text = "余额",
            bounds = listOf(0, 0, 10, 10),
        )
        val parent = serialize(
            ordinal = 0, className = "android.view.ViewGroup",
            clickable = true, scrollable = true,
            bounds = listOf(0, 0, 1080, 2400), actions = listOf(4096, 8192), children = listOf(child),
        )
        @Suppress("UNCHECKED_CAST")
        val kids = parent["children"] as List<Map<String, Any>>
        assertEquals(1, kids.size)
        assertEquals(1, kids[0]["id"])
    }

    @Test fun `global action mapping is closed over back home recents`() {
        assertEquals(1, XwA11yNodes.globalActionId("back"))
        assertEquals(2, XwA11yNodes.globalActionId("home"))
        assertEquals(3, XwA11yNodes.globalActionId("recents"))
        assertEquals(null, XwA11yNodes.globalActionId("notifications"))
    }
}
