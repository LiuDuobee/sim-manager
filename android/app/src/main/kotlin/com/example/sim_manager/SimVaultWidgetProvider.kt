package com.example.sim_manager

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/**
 * Home-screen App Widget displaying the 3 SIM cards with the nearest keep-alive
 * or plan deadlines (carrier, last 4 phone digits, remaining days).
 *
 * Reads a local JSON snapshot written by Flutter via `simvault/widget`
 * MethodChannel into private SharedPreferences — completely offline.
 */
class SimVaultWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (widgetId in appWidgetIds) {
            updateWidget(context, appWidgetManager, widgetId)
        }
    }

    companion object {
        const val PREFS_NAME = "simvault_widget_prefs"
        const val KEY_SNAPSHOT = "snapshot_json"
        const val EXTRA_CARD_ID = "simvault_card_id"

        private val ROW_IDS = intArrayOf(R.id.row_0, R.id.row_1, R.id.row_2)
        private val CARRIER_IDS = intArrayOf(
            R.id.row_0_carrier, R.id.row_1_carrier, R.id.row_2_carrier
        )
        private val TAIL_IDS = intArrayOf(
            R.id.row_0_tail, R.id.row_1_tail, R.id.row_2_tail
        )
        private val DAYS_IDS = intArrayOf(
            R.id.row_0_days, R.id.row_1_days, R.id.row_2_days
        )

        fun saveAndRefresh(context: Context, json: String) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_SNAPSHOT, json)
                .apply()
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(
                ComponentName(context, SimVaultWidgetProvider::class.java)
            )
            for (id in ids) {
                updateWidget(context, manager, id)
            }
        }

        fun updateWidget(
            context: Context,
            manager: AppWidgetManager,
            widgetId: Int
        ) {
            val views = RemoteViews(context.packageName, R.layout.simvault_widget)

            // Tapping the header opens SIMVault directly.
            val openAppIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openAppPi = PendingIntent.getActivity(
                context,
                0,
                openAppIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_header, openAppPi)

            val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_SNAPSHOT, null)
            val items = parseItems(raw)

            if (items.isEmpty()) {
                views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
                views.setOnClickPendingIntent(R.id.widget_empty, openAppPi)
                for (rowId in ROW_IDS) {
                    views.setViewVisibility(rowId, View.GONE)
                }
            } else {
                views.setViewVisibility(R.id.widget_empty, View.GONE)
                for (i in ROW_IDS.indices) {
                    if (i < items.size) {
                        val item = items[i]
                        views.setViewVisibility(ROW_IDS[i], View.VISIBLE)
                        views.setTextViewText(CARRIER_IDS[i], item.carrier)
                        val tailLabel = if (item.tail4 == "—") "未录号" else "尾号 ${item.tail4}"
                        views.setTextViewText(TAIL_IDS[i], tailLabel)
                        val daysLabel = if (item.days < 0) {
                            "过期 ${-item.days} 天"
                        } else {
                            "剩 ${item.days} 天"
                        }
                        views.setTextViewText(DAYS_IDS[i], daysLabel)
                        views.setTextColor(DAYS_IDS[i], urgencyColor(item.days))

                        val cardIntent = Intent(context, MainActivity::class.java).apply {
                            action = Intent.ACTION_VIEW
                            data = Uri.parse("simvault://card/${Uri.encode(item.id)}")
                            putExtra(EXTRA_CARD_ID, item.id)
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                        }
                        val cardPi = PendingIntent.getActivity(
                            context,
                            100 + i,
                            cardIntent,
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                        )
                        views.setOnClickPendingIntent(ROW_IDS[i], cardPi)
                    } else {
                        views.setViewVisibility(ROW_IDS[i], View.GONE)
                    }
                }
            }

            manager.updateAppWidget(widgetId, views)
        }

        private data class Item(
            val id: String,
            val carrier: String,
            val tail4: String,
            val days: Int
        )

        private fun parseItems(raw: String?): List<Item> {
            if (raw.isNullOrBlank()) return emptyList()
            return try {
                val root = JSONObject(raw)
                val arr = root.optJSONArray("items") ?: return emptyList()
                val out = ArrayList<Item>(minOf(arr.length(), 3))
                for (i in 0 until minOf(arr.length(), 3)) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val id = obj.optString("id", "")
                    val carrier = obj.optString("carrier", "")
                    if (id.isEmpty() || carrier.isEmpty()) continue
                    val tail4 = obj.optString("tail4", "—")
                    val deadline = obj.optString("deadline", "")
                    val storedDays = obj.optInt("days", 0)
                    val liveDays = daysUntil(deadline) ?: storedDays
                    out.add(Item(id, carrier, tail4, liveDays))
                }
                out
            } catch (_: Exception) {
                emptyList()
            }
        }

        /**
         * Computes whole calendar days from local today to `YYYY-MM-DD` using
         * UTC midnights so DST 23h/25h transitions never truncate the count.
         */
        private fun daysUntil(isoDate: String): Int? {
            val parts = isoDate.split("-")
            if (parts.size != 3) return null
            val y = parts[0].toIntOrNull() ?: return null
            val m = parts[1].toIntOrNull() ?: return null
            val d = parts[2].toIntOrNull() ?: return null
            val localNow = Calendar.getInstance()
            val utc = TimeZone.getTimeZone("UTC")
            val todayUtc = Calendar.getInstance(utc).apply {
                clear()
                set(
                    localNow.get(Calendar.YEAR),
                    localNow.get(Calendar.MONTH),
                    localNow.get(Calendar.DAY_OF_MONTH)
                )
            }
            val targetUtc = Calendar.getInstance(utc).apply {
                clear()
                set(y, m - 1, d)
            }
            val diffMs = targetUtc.timeInMillis - todayUtc.timeInMillis
            return TimeUnit.MILLISECONDS.toDays(diffMs).toInt()
        }

        private fun urgencyColor(days: Int): Int = when {
            days <= 15 -> Color.parseColor("#FB7185") // P1 rose
            days <= 60 -> Color.parseColor("#FBBF24") // P2 amber
            else -> Color.parseColor("#34D399") // OK emerald
        }
    }
}
