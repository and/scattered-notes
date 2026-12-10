package com.scatterednotes.update

import android.content.pm.PackageInstaller

/** What to do with a result from Android's installer. */
object InstallStatus {
    enum class Step { IGNORE, ASK_USER, DONE, FAILED }

    /**
     * The step for [status] of install session [session], when [pending] is the session this app started.
     * A result for any other session, or when none was started, is not this app's and is left alone.
     */
    fun step(status: Int, session: Int, pending: Int?): Step = when {
        pending == null || session != pending -> Step.IGNORE
        status == PackageInstaller.STATUS_PENDING_USER_ACTION -> Step.ASK_USER
        status == PackageInstaller.STATUS_SUCCESS || status == PackageInstaller.STATUS_FAILURE_ABORTED -> Step.DONE
        else -> Step.FAILED
    }
}
