package com.friend.ios.a11y

/**
 * Pure serialization policy for the accessibility snapshot: the interesting
 * filter (Buddy: text/desc/tooltip/error/paneTitle present OR any of the
 * interaction affordances), the walk descent predicate shared by snapshot
 * and locate, and the node map shape. No Android types, so the JVM test
 * covers it directly.
 */
internal object XwA11yNodes {

    /**
     * Descent predicate used by BOTH tree walks (snapshot walk and nodeAt
     * locate): interesting nodes are always opened — their subtree is part of
     * the output — while boring containers are only opened above the last
     * usable depth. Sharing this predicate keeps node ids stable between the
     * snapshot that minted them and the locate that resolves them.
     */
    fun shouldDescend(interesting: Boolean, depth: Int, maxDepth: Int): Boolean =
        interesting || depth < maxDepth - 1

    fun isInteresting(
        text: String?,
        contentDescription: String?,
        tooltip: String?,
        error: String?,
        paneTitle: String?,
        clickable: Boolean,
        editable: Boolean,
        scrollable: Boolean,
        checkable: Boolean,
        longClickable: Boolean,
    ): Boolean =
        !text.isNullOrEmpty() || !contentDescription.isNullOrEmpty() ||
            !tooltip.isNullOrEmpty() || !error.isNullOrEmpty() || !paneTitle.isNullOrEmpty() ||
            clickable || editable || scrollable || checkable || longClickable

    fun serialize(
        ordinal: Int,
        className: String?,
        text: String?,
        contentDescription: String?,
        tooltip: String?,
        error: String?,
        paneTitle: String?,
        viewId: String?,
        password: Boolean,
        clickable: Boolean,
        scrollable: Boolean,
        editable: Boolean,
        checkable: Boolean,
        checked: Boolean,
        selected: Boolean,
        enabled: Boolean,
        bounds: List<Int>,
        actions: List<Int>,
        children: List<Map<String, Any>>,
    ): Map<String, Any> {
        val map = linkedMapOf<String, Any>(
            "id" to ordinal,
            "className" to (className ?: ""),
            "text" to (text ?: ""),
            "contentDescription" to (contentDescription ?: ""),
            "tooltip" to (tooltip ?: ""),
            "error" to (error ?: ""),
            "paneTitle" to (paneTitle ?: ""),
            "viewIdResourceName" to (viewId ?: ""),
            "password" to password,
            "clickable" to clickable,
            "scrollable" to scrollable,
            "editable" to editable,
            "checkable" to checkable,
            "checked" to checked,
            "selected" to selected,
            "enabled" to enabled,
            "bounds" to bounds,
            "actionIds" to actions.map(::actionName),
        )
        if (children.isNotEmpty()) map["children"] = children
        return map
    }

    /**
     * Names for the performAction ids the snapshot advertises. Values are the
     * int ACTION_* bit constants of AccessibilityNodeInfo (the deprecated
     * getActions() mask); accessibility actions that only exist as
     * AccessibilityAction objects have no int bit and never appear here.
     */
    fun actionName(id: Int): String = when (id) {
        1 -> "focus"                       // ACTION_FOCUS
        2 -> "clear_focus"                  // ACTION_CLEAR_FOCUS
        4 -> "select"                       // ACTION_SELECT
        8 -> "clear_selection"              // ACTION_CLEAR_SELECTION
        16 -> "click"                       // ACTION_CLICK
        32 -> "long_click"                  // ACTION_LONG_CLICK
        64 -> "accessibility_focus"         // ACTION_ACCESSIBILITY_FOCUS
        128 -> "clear_accessibility_focus" // ACTION_CLEAR_ACCESSIBILITY_FOCUS
        256 -> "next_at_movement_granularity"   // ACTION_NEXT_AT_MOVEMENT_GRANULARITY
        512 -> "previous_at_movement_granularity" // ACTION_PREVIOUS_AT_MOVEMENT_GRANULARITY
        1024 -> "next_html_element"         // ACTION_NEXT_HTML_ELEMENT
        2048 -> "previous_html_element"     // ACTION_PREVIOUS_HTML_ELEMENT
        4096 -> "scroll_forward"            // ACTION_SCROLL_FORWARD
        8192 -> "scroll_backward"           // ACTION_SCROLL_BACKWARD
        16384 -> "copy"                     // ACTION_COPY
        32768 -> "paste"                    // ACTION_PASTE
        65536 -> "cut"                      // ACTION_CUT
        131072 -> "set_selection"           // ACTION_SET_SELECTION
        262144 -> "expand"                  // ACTION_EXPAND
        524288 -> "collapse"                // ACTION_COLLAPSE
        1048576 -> "dismiss"                // ACTION_DISMISS
        2097152 -> "set_text"              // ACTION_SET_TEXT
        else -> "action_$id"
    }

    /** Global action names accepted by the plugin's globalAction method. */
    fun globalActionId(name: String): Int? = when (name) {
        "back" -> 1    // GLOBAL_ACTION_BACK
        "home" -> 2    // GLOBAL_ACTION_HOME
        "recents" -> 3 // GLOBAL_ACTION_RECENTS
        else -> null
    }
}
