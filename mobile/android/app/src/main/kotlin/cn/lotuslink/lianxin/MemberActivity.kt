package cn.lotuslink.lianxin

import android.app.Activity
import android.os.Bundle

/** A restored media task must acquire the current process's entitlement
 * before inflating controls, opening a file or accessing the camera. */
abstract class MemberActivity : Activity() {
    private var token: Any? = null
    protected val entitled: Boolean get() = !isFinishing && Membership.permits(token)

    final override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        token = Membership.session
        if (!entitled) { finish(); return }
        Membership.watch(this) { finish() }
        openMember()
    }

    protected abstract fun openMember()

    override fun onResume() {
        super.onResume()
        if (!entitled) finish()
    }

    override fun onDestroy() {
        Membership.forget(this)
        token = null
        super.onDestroy()
    }
}
