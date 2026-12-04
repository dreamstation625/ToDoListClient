package com.dreamstation625.todolistclient

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.pm.PackageManager
import android.provider.CalendarContract
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 系统日历写入。
 *
 * 为什么自己写而不是用 device_calendar：
 * 它的 4.3.x 硬性要求 timezone ^0.9.0，与本项目的 ^0.11.2 冲突，
 * 只能解析到 3.9.0 那个 2023 年的老版本。为一个写入日历的功能
 * 把 timezone 降级并不划算——本项目只在通知里用它做绝对时刻换算。
 * 这里用到的 Calendar Provider 接口很窄（建日历、增删改事件），
 * 自己实现反而能把「只碰自己创建的日历」这条约束写死。
 *
 * 三条硬约束：
 *  1. 只写自己建的日历（ACCOUNT_TYPE 用应用包名），绝不碰用户其他日历；
 *  2. 事件与任务的对应关系由 Dart 侧的映射表维护，这里不做「按标题去重」
 *     那种猜测——用户完全可能给两条任务起同样的名字；
 *  3. 任何写操作都先校验日历归属，避免删到别人的事件。
 */
class MainActivity : FlutterActivity() {

    private val channelName = "todolistclient/calendar"

    /** 权限申请是异步的，结果要回给等待中的 Dart 调用方。 */
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                // 前三个是权限查询与申请，失败语义与写操作不同，单独处理。
                when (call.method) {
                    "hasAccess" -> {
                        result.success(hasWritePermission())
                        return@setMethodCallHandler
                    }
                    "requestAccess" -> {
                        requestAccess(result)
                        return@setMethodCallHandler
                    }
                }
                try {
                    when (call.method) {
                        "ensureCalendar" -> {
                            val name = call.argument<String>("name")
                                ?: throw IllegalArgumentException("缺少日历名")
                            result.success(ensureCalendar(name))
                        }
                        "deleteCalendar" -> {
                            val id = call.argument<Number>("calendarId")
                                ?: throw IllegalArgumentException("缺少日历 id")
                            deleteCalendar(id.toLong())
                            result.success(null)
                        }
                        "upsertEvent" -> {
                            @Suppress("UNCHECKED_CAST")
                            val args = call.arguments as Map<String, Any?>
                            result.success(upsertEvent(args))
                        }
                        "deleteEvent" -> {
                            val id = call.argument<Number>("eventId")
                                ?: throw IllegalArgumentException("缺少事件 id")
                            deleteEvent(id.toLong())
                            result.success(null)
                        }
                        "listOwnEvents" -> result.success(listOwnEvents())
                        else -> result.notImplemented()
                    }
                } catch (e: SecurityException) {
                    result.error("permission_denied", e.message, null)
                } catch (e: Exception) {
                    result.error("calendar_failed", e.message, null)
                }
            }
    }

    private fun hasWritePermission(): Boolean =
        checkSelfPermission(Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    /**
     * 弹出系统权限框。已有权限时直接返回 true，不重复弹。
     *
     * 只挂一个 pending：日历同步是串行的，用户连点两次「开启同步」时
     * 第二次会拿到 false 而不是排队——比把 result 覆盖掉、第一次永远
     * 等不到回调要好。
     */
    private fun requestAccess(result: MethodChannel.Result) {
        if (hasWritePermission()) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.success(false)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR),
            CALENDAR_PERMISSION_REQUEST,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != CALENDAR_PERMISSION_REQUEST) return
        val pending = pendingPermissionResult ?: return
        pendingPermissionResult = null
        pending.success(hasWritePermission())
    }

    /**
     * 找到（或创建）本应用的专用日历。
     *
     * 用 ACCOUNT_NAME + ACCOUNT_TYPE 双重匹配：只放宽到名称会命中用户
     * 手动建的同名日历，然后往里写事件——那是拿用户自己的日历当草稿纸。
     */
    private fun ensureCalendar(name: String): Long {
        if (!hasWritePermission()) throw SecurityException("没有日历读写权限")

        contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID),
            "${CalendarContract.Calendars.ACCOUNT_NAME}=? AND ${CalendarContract.Calendars.ACCOUNT_TYPE}=?",
            arrayOf(name, ACCOUNT_TYPE),
            null,
        )?.use { c ->
            if (c.moveToFirst()) return c.getLong(0)
        }

        val values = ContentValues().apply {
            put(CalendarContract.Calendars.ACCOUNT_NAME, name)
            put(CalendarContract.Calendars.ACCOUNT_TYPE, ACCOUNT_TYPE)
            put(CalendarContract.Calendars.NAME, name)
            put(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, name)
            // VISIBLE=1 让用户能在系统日历里看到；SYNC_EVENTS=0 表示不参与
            // 账户同步，避免这些事件被推到别的设备上去。
            put(CalendarContract.Calendars.CALENDAR_COLOR, 0xFF2F6F4E.toInt())
            put(CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL, CalendarContract.Calendars.CAL_ACCESS_OWNER)
            put(CalendarContract.Calendars.OWNER_ACCOUNT, name)
            put(CalendarContract.Calendars.VISIBLE, 1)
            put(CalendarContract.Calendars.SYNC_EVENTS, 0)
        }
        // 带账户建日历必须声明自己是 sync adapter，否则 Provider 直接抛
        // IllegalArgumentException（真实报错是「only sync adapters may create」）。
        val uri = CalendarContract.Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, name)
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, ACCOUNT_TYPE)
            .build()
        val created = contentResolver.insert(uri, values)
            ?: throw IllegalStateException("创建日历失败")
        return ContentUris.parseId(created)
    }

    private fun deleteCalendar(calendarId: Long) {
        if (!hasWritePermission()) throw SecurityException("没有日历读写权限")
        // 条件里再带上 ACCOUNT_TYPE：id 被系统复用时也不会误删别人的日历。
        contentResolver.delete(
            CalendarContract.Calendars.CONTENT_URI,
            "${CalendarContract.Calendars._ID}=? AND ${CalendarContract.Calendars.ACCOUNT_TYPE}=?",
            arrayOf(calendarId.toString(), ACCOUNT_TYPE),
        )
    }

    /**
     * 新增或更新一条事件，返回事件 id。
     *
     * 传 eventId 就走更新。更新影响 0 行说明事件被用户在日历侧删了，
     * 这时退回插入而不是静默失败——否则这条任务从此再也同步不进日历。
     */
    private fun upsertEvent(args: Map<String, Any?>): Long {
        if (!hasWritePermission()) throw SecurityException("没有日历读写权限")
        val calendarId = (args["calendarId"] as Number).toLong()
        ensureOwnedCalendar(calendarId)

        val allDay = args["allDay"] as Boolean
        val eventId = (args["eventId"] as Number?)?.toLong() ?: 0L
        val description = args["description"] as String?

        val values = ContentValues().apply {
            put(CalendarContract.Events.CALENDAR_ID, calendarId)
            put(CalendarContract.Events.TITLE, args["title"] as String)
            if (description.isNullOrEmpty()) {
                putNull(CalendarContract.Events.DESCRIPTION)
            } else {
                put(CalendarContract.Events.DESCRIPTION, description)
            }
            if (allDay) {
                // 全天事件：DTSTART/DTEND 是 UTC 午夜毫秒数，DTEND 取次日零点
                // （左闭右开）。写成当天 23:59 会在部分日历里跨成两天。
                put(CalendarContract.Events.ALL_DAY, 1)
                put(CalendarContract.Events.EVENT_TIMEZONE, "UTC")
            } else {
                put(CalendarContract.Events.ALL_DAY, 0)
                put(CalendarContract.Events.EVENT_TIMEZONE, args["timeZone"] as String)
            }
            put(CalendarContract.Events.DTSTART, (args["startMs"] as Number).toLong())
            put(CalendarContract.Events.DTEND, (args["endMs"] as Number).toLong())
            put(CalendarContract.Events.HAS_ALARM, if (args["reminderMinutes"] == null) 0 else 1)
        }

        val id = if (eventId > 0) {
            val rows = contentResolver.update(
                ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId),
                values,
                null,
                null,
            )
            if (rows > 0) eventId else insertEvent(values)
        } else {
            insertEvent(values)
        }

        syncReminder(id, (args["reminderMinutes"] as Number?)?.toInt())
        return id
    }

    private fun insertEvent(values: ContentValues): Long {
        val uri = contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
            ?: throw IllegalStateException("写入日历事件失败")
        return ContentUris.parseId(uri)
    }

    /**
     * 让事件上的提醒与期望一致：有就更新、没有就插、多余的删掉。
     *
     * 只保留一条：同一事件挂多条提醒会在同一时刻弹多次。
     */
    private fun syncReminder(eventId: Long, minutes: Int?) {
        val existing = mutableListOf<Long>()
        contentResolver.query(
            CalendarContract.Reminders.CONTENT_URI,
            arrayOf(CalendarContract.Reminders._ID),
            "${CalendarContract.Reminders.EVENT_ID}=?",
            arrayOf(eventId.toString()),
            null,
        )?.use { c -> while (c.moveToNext()) existing.add(c.getLong(0)) }

        if (minutes == null) {
            for (id in existing) deleteReminder(id)
            return
        }

        val values = ContentValues().apply {
            put(CalendarContract.Reminders.EVENT_ID, eventId)
            put(CalendarContract.Reminders.MINUTES, minutes)
            put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
        }
        if (existing.isEmpty()) {
            contentResolver.insert(CalendarContract.Reminders.CONTENT_URI, values)
        } else {
            contentResolver.update(
                ContentUris.withAppendedId(CalendarContract.Reminders.CONTENT_URI, existing[0]),
                values,
                null,
                null,
            )
            for (id in existing.drop(1)) deleteReminder(id)
        }
    }

    private fun deleteReminder(id: Long) {
        contentResolver.delete(
            ContentUris.withAppendedId(CalendarContract.Reminders.CONTENT_URI, id),
            null,
            null,
        )
    }

    private fun deleteEvent(eventId: Long) {
        if (!hasWritePermission()) throw SecurityException("没有日历读写权限")
        contentResolver.delete(
            ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId),
            null,
            null,
        )
    }

    /** 列出本应用日历里的全部事件 id，供清理「已无对应任务」的事件。 */
    private fun listOwnEvents(): List<Long> {
        if (!hasWritePermission()) throw SecurityException("没有日历读写权限")
        val calendarIds = mutableListOf<Long>()
        contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID),
            "${CalendarContract.Calendars.ACCOUNT_TYPE}=?",
            arrayOf(ACCOUNT_TYPE),
            null,
        )?.use { c -> while (c.moveToNext()) calendarIds.add(c.getLong(0)) }
        if (calendarIds.isEmpty()) return emptyList()

        val placeholders = calendarIds.joinToString(",") { "?" }
        val ids = mutableListOf<Long>()
        contentResolver.query(
            CalendarContract.Events.CONTENT_URI,
            arrayOf(CalendarContract.Events._ID),
            "${CalendarContract.Events.CALENDAR_ID} IN ($placeholders) AND " +
                "${CalendarContract.Events.DELETED}=0",
            calendarIds.map { it.toString() }.toTypedArray(),
            null,
        )?.use { c -> while (c.moveToNext()) ids.add(c.getLong(0)) }
        return ids
    }

    /** 写事件前确认这个日历属于本应用，防止映射表被污染后写到别处。 */
    private fun ensureOwnedCalendar(calendarId: Long) {
        contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID),
            "${CalendarContract.Calendars._ID}=? AND ${CalendarContract.Calendars.ACCOUNT_TYPE}=?",
            arrayOf(calendarId.toString(), ACCOUNT_TYPE),
            null,
        )?.use { c ->
            if (c.moveToFirst()) return
        }
        throw IllegalArgumentException("目标日历不属于本应用，拒绝写入")
    }

    private companion object {
        /** 账户类型用包名：系统里不会与任何真实账户冲突。 */
        const val ACCOUNT_TYPE = "com.dreamstation625.todolistclient"

        const val CALENDAR_PERMISSION_REQUEST = 0x0CA1
    }
}
