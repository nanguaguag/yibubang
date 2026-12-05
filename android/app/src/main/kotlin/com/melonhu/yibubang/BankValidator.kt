package com.melonhu.yibubang

import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Independent read-only connections keep full scans off sqflite's foreground worker. */
object BankValidator {
    private val executor = Executors.newSingleThreadExecutor()
    private val main by lazy { Handler(Looper.getMainLooper()) }

    fun validate(path: String, expectedBankId: String?, result: MethodChannel.Result) {
        executor.execute {
            val answer = try {
                inspect(path, expectedBankId)
            } catch (error: Exception) {
                invalid("无法读取题库 SQLite：${error.message}")
            }
            main.post { result.success(answer) }
        }
    }

    private fun invalid(message: String): Map<String, Any?> =
        mapOf("valid" to false, "message" to message)

    private fun scalar(db: SQLiteDatabase, sql: String): String? =
        db.rawQuery(sql, null).use { if (it.moveToFirst()) it.getString(0) else null }

    internal fun inspect(path: String, expectedBankId: String?): Map<String, Any?> {
        SQLiteDatabase.openDatabase(path, null, SQLiteDatabase.OPEN_READONLY,
            android.database.DatabaseErrorHandler { /* Preserve a corrupt source for recovery. */ }).use { db ->
            val tables = mutableSetOf<String>()
            db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'", null).use {
                while (it.moveToNext()) tables.add(it.getString(0))
            }
            val missing = setOf("BankMeta", "Identity", "Subject", "Chapter", "Question",
                "IdentitySubject", "IdentityChapter", "IdentityQuestion") - tables
            if (missing.isNotEmpty()) return invalid("题库缺少必要数据表：${missing.joinToString("、")}")
            val meta = mutableMapOf<String, Any?>()
            db.rawQuery("SELECT * FROM BankMeta LIMIT 2", null).use { cursor ->
                if (cursor.count != 1) return invalid("题库 BankMeta 元数据缺失")
                cursor.moveToFirst()
                for (column in 0 until cursor.columnCount) {
                    meta[cursor.getColumnName(column)] = when (cursor.getType(column)) {
                        Cursor.FIELD_TYPE_NULL -> null
                        Cursor.FIELD_TYPE_INTEGER -> cursor.getLong(column)
                        Cursor.FIELD_TYPE_FLOAT -> cursor.getDouble(column)
                        Cursor.FIELD_TYPE_BLOB -> cursor.getBlob(column)
                        else -> cursor.getString(column)
                    }
                }
            }
            val bankId = meta["bank_id"] as? String
            if (bankId.isNullOrEmpty()) return invalid("题库 bank_id 为空")
            if (expectedBankId != null && bankId != expectedBankId) {
                return invalid("题库标识不匹配：文件为 $bankId，目标为 $expectedBankId")
            }
            if ((meta["schema_version"] as? Number)?.toInt() != 1) {
                return invalid("不支持的题库结构版本：${meta["schema_version"]}")
            }
            db.rawQuery("PRAGMA integrity_check", null).use {
                if (!it.moveToFirst() || it.getString(0) != "ok" || it.moveToNext()) {
                    return invalid("SQLite 完整性检查失败")
                }
            }
            db.rawQuery("PRAGMA foreign_key_check", null).use {
                if (it.moveToFirst()) return invalid("题库存在无效的数据关系引用")
            }
            db.rawQuery("SELECT id FROM Identity WHERE parent_id='-1'", null).use {
                if (it.count != 1) return invalid("题库必须且只能属于一个顶层学科")
                it.moveToFirst()
                meta["identity_id"] = it.getString(0)
            }
            for ((table, field) in mapOf("Question" to "question_count",
                "IdentityQuestion" to "relation_count", "Subject" to "subject_count",
                "Chapter" to "chapter_count")) {
                val count = scalar(db, "SELECT COUNT(*) FROM $table")!!.toLong()
                if (count == 0L && (table == "Question" || table == "IdentityQuestion")) {
                    return invalid("题库没有可用题目")
                }
                val declared = meta[field] as? Number
                if (declared != null && declared.toLong() != count) {
                    return invalid("题库元数据统计与实际内容不一致")
                }
            }
            return mapOf("valid" to true, "metadata" to meta)
        }
    }
}
