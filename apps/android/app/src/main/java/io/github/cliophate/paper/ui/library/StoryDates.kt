package io.github.cliophate.paper.ui.library

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale

object StoryDates {
    fun day(timestamp: Long, zone: ZoneId): LocalDate = Instant.ofEpochMilli(timestamp).atZone(zone).toLocalDate()

    fun heading(day: LocalDate, today: LocalDate, locale: Locale): String =
        when (ChronoUnit.DAYS.between(day, today)) {
            0L -> "Today"
            1L -> "Yesterday"
            in 2L..6L -> day.dayOfWeek.getDisplayName(TextStyle.FULL, locale)
            else -> DateTimeFormatter.ofPattern(if (day.year == today.year) "d MMMM" else "d MMMM yyyy", locale).format(day)
        }

    /** Short enough for a list row: 5m, 3h, then the date. */
    fun age(timestamp: Long, now: Long, zone: ZoneId, locale: Locale): String {
        val minutes = (now - timestamp) / 60_000
        return when {
            minutes < 1 -> "now"
            minutes < 60 -> "${minutes}m"
            minutes < 24 * 60 -> "${minutes / 60}h"
            else -> DateTimeFormatter.ofPattern("d MMM", locale).format(day(timestamp, zone))
        }
    }
}
