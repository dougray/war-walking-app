package com.warwalking.app.data

import java.text.NumberFormat

/** Locale-grouped integer, e.g. 12345 -> "12,345". */
fun formatCount(value: Long): String = NumberFormat.getIntegerInstance().format(value)
fun formatCount(value: Int): String = formatCount(value.toLong())

fun pluralize(count: Int, singular: String, plural: String = singular + "s"): String =
    "${formatCount(count)} ${if (count == 1) singular else plural}"

/**
 * The History card's numbers line, plus an optional note explaining why
 * there are no points. Points are only ever awarded for Health Connect-
 * verified steps (the anti-cheat rule), so a walk without them says so
 * instead of showing a misleading "0 steps · 0 pts".
 */
data class SessionSummary(val line: String, val note: String?)

fun WalkSessionEntity.summary(): SessionSummary {
    val aps = pluralize(apDiscovered, "AP")
    return when {
        isSimulated -> SessionSummary(
            "Simulated · $aps",
            "Test data from a simulated scanner: never uploaded, no points or streak."
        )
        stepsVerified -> SessionSummary(
            "${pluralize(stepsCounted, "step")} · $aps · ${formatCount(pointsEarned)} pts",
            null
        )
        sensorSteps != null -> SessionSummary(
            "~${pluralize(sensorSteps, "step")} (unverified) · $aps",
            "No points: steps weren't verified by Health Connect."
        )
        else -> SessionSummary(
            "Steps not counted · $aps",
            "No points: steps weren't verified by Health Connect."
        )
    }
}
