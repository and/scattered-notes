package com.scatterednotes.update

import android.content.pm.PackageInstaller
import com.scatterednotes.update.InstallStatus.Step
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class InstallStatusTests {
    @Test
    fun aResultIsOnlyTakenForTheSessionThisAppStarted() {
        val ask = PackageInstaller.STATUS_PENDING_USER_ACTION
        assertEquals(Step.ASK_USER, InstallStatus.step(ask, session = 7, pending = 7))
        assertEquals(Step.IGNORE, InstallStatus.step(ask, session = 8, pending = 7))
        assertEquals(Step.IGNORE, InstallStatus.step(ask, session = 7, pending = null))
        assertEquals("a result without a session", Step.IGNORE, InstallStatus.step(ask, session = -1, pending = null))
    }

    @Test
    fun theEndOfAnInstallIsToldApart() {
        assertEquals(Step.DONE, InstallStatus.step(PackageInstaller.STATUS_SUCCESS, 7, 7))
        assertEquals(Step.DONE, InstallStatus.step(PackageInstaller.STATUS_FAILURE_ABORTED, 7, 7))
        assertEquals(Step.FAILED, InstallStatus.step(PackageInstaller.STATUS_FAILURE_STORAGE, 7, 7))
        assertEquals(Step.FAILED, InstallStatus.step(PackageInstaller.STATUS_FAILURE, 7, 7))
    }

    @Test
    fun waitingForAndroidsQuestionDoesNotBlockAnotherCheck() {
        assertTrue(Updater.State.Checking.isBusy)
        assertTrue(Updater.State.Downloading.isBusy)
        // Android does not say when its question is left unanswered; checking again must stay possible
        assertFalse(Updater.State.Confirming.isBusy)
        assertFalse(Updater.State.Idle.isBusy)
        assertFalse(Updater.State.UpToDate.isBusy)
        assertFalse(Updater.State.Failed("no").isBusy)
    }
}
