package cn.lotuslink.lianxin

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger

/**
 * Open-source SpanSend edition: no legacy card-key or license gate.
 * Keeps a lightweight process-wide session token for native resource lifecycle checks.
 */
internal object Membership {
    private val openSession = Any()

    val session: Any? get() = openSession
    val ready: Boolean get() = true
    fun permits(token: Any?): Boolean = token === openSession

    fun watch(owner: Any, stop: () -> Unit) {}
    fun forget(owner: Any) {}
    fun refresh() {}
    fun attach(context: Context, messenger: BinaryMessenger) {}
    fun requireForAccount(app: Context) {}
}
