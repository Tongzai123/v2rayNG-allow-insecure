package com.v2ray.ang.handler

import com.v2ray.ang.dto.CheckUpdateResult

object UpdateCheckerManager {
    @Suppress("UNUSED_PARAMETER")
    suspend fun checkForUpdate(includePreRelease: Boolean = false): CheckUpdateResult =
        CheckUpdateResult(hasUpdate = false)
}
