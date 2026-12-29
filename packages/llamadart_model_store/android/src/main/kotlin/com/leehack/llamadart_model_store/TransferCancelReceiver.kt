package com.leehack.llamadart_model_store

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** The notification's cancel action. */
class TransferCancelReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!transfersSupported()) return
        val id = intent.data?.schemeSpecificPart ?: return
        transferCenter(context).cancel(id, report = true)
    }
}
