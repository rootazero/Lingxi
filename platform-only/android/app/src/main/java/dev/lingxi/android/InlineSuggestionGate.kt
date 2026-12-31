package dev.lingxi.android

/**
 * 内联建议的会话闸门。系统没有交给输入法可比较的字段令牌，
 * 因此用本地编辑器代次、连接身份和响应序号隔离异步回调：
 * 新请求、输入重启、视图结束、隐藏和销毁都让旧回调失效。
 */
internal class InlineSuggestionGate {
    private var responses = 0L
    private var paired = false
    private var requestEditor = -1L
    private var requestConnection = -1L

    /** 发起请求。上一个请求和它的回调立即失效。 */
    fun begin(editor: Long, connection: Long) {
        invalidate()
        paired = true
        requestEditor = editor
        requestConnection = connection
    }

    /**
     * 接收响应。返回新的响应序号，负数表示拒绝：
     * 没有配对请求、空响应、字段代次或连接变了都拒绝。
     */
    fun accept(editor: Long, connection: Long, hasSuggestions: Boolean): Long {
        if (!paired || editor != requestEditor || connection != requestConnection) {
            invalidate()
            return -1
        }
        dismiss()
        return if (hasSuggestions) responses else -1
    }

    /** 筛选为空或暂时不能展示时，只撤销当前响应，系统仍可继续发送。 */
    fun dismiss() {
        responses++
    }

    /** 输入重启、视图结束、隐藏或销毁时作废整个请求。 */
    fun invalidate() {
        paired = false
        dismiss()
    }

    /** 当前有效的响应序号，异步回调用它判断自己是否已经过期。 */
    fun responseSequence(): Long = responses
}
