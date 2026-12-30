package com.zarz.mornye

import androidx.media3.common.C
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt
import xyz.luan.audioplayers.player.EqualizerSettings

/** The `setReverb` configuration: how much room, how large, how soft. Each is 0 to 1. */
internal data class ReverbSettings(val mix: Double, val size: Double, val damping: Double) {
    companion object {
        /** Null while the reverb is off. */
        fun parse(data: Map<String, Any?>): ReverbSettings? {
            if (data["enabled"] != true) return null
            fun number(key: String): Double =
                (data[key] as? Number)?.toDouble()?.takeIf { it in 0.0..1.0 } ?: error("Invalid reverb")
            return ReverbSettings(number("mix"), number("size"), number("damping")).takeIf { it.mix > 0 }
        }
    }
}

/**
 * A room around the song: eight feedback combs in parallel and four
 * all-passes in a row for each ear, with the public domain tunings of
 * Jezar's Freeverb. `Reverb.swift` holds the same one.
 *
 * Any thread asks for settings with [configure]. The playback thread owns
 * everything else and slides to them, so a slider does not click and turning
 * the room off lets it fade. Mono and stereo only: surround mixes bring
 * their own room.
 */
internal class ReverbDsp : PcmStage {
    /** One delay line; [store] is the comb's low-pass. */
    private class Line(size: Int) {
        val samples = FloatArray(size)
        var position = 0
        var store = 0f

        fun clear() {
            samples.fill(0f)
            position = 0
            store = 0f
        }
    }

    @Volatile
    private var wanted: ReverbSettings? = null

    private var rate = 0
    private var channels = 0
    private var combs = emptyArray<Array<Line>>()
    private var passes = emptyArray<Array<Line>>()

    // What plays now, sliding to what is wanted.
    private var dry = 1f
    private var wet = 0f
    private var feedback = 0f
    private var softness = 0f
    private var slide = 1f
    private var peakGain = 1f
    private var peakRelease = 0f

    /** Whether the lines hold sound. */
    private var ringing = false
    private val frame = FloatArray(2)

    /** Stays true after the room was turned off, until it has faded. */
    override val active: Boolean get() = wanted != null || ringing

    fun configure(data: Map<String, Any?>) {
        wanted = ReverbSettings.parse(data)
    }

    override fun prepare(sampleRate: Int, channelCount: Int) {
        // The next song of a queue rings on in the room of the last one.
        if (sampleRate == rate && channelCount == channels) return
        rate = sampleRate
        channels = channelCount
        val scale = sampleRate / TUNED_RATE
        fun lines(tuning: IntArray) = Array(if (channelCount in 1..2) channelCount else 0) { channel ->
            Array(tuning.size) { Line(max(1, ((tuning[it] + channel * SPREAD) * scale).roundToInt())) }
        }
        combs = lines(COMBS)
        passes = lines(PASSES)
        slide = if (sampleRate > 0) (1 - exp(-1.0 / (sampleRate * 0.020))).toFloat() else 1f
        peakRelease = if (sampleRate > 0) (1 - exp(-1.0 / (sampleRate * 0.060))).toFloat() else 1f
        reset()
    }

    override fun reset() {
        for (line in combs) line.forEach(Line::clear)
        for (line in passes) line.forEach(Line::clear)
        dry = 1f
        wet = 0f
        peakGain = 1f
        ringing = false
    }

    override fun process(input: ByteBuffer, output: ByteBuffer, encoding: Int): Boolean {
        val width = when (encoding) {
            C.ENCODING_PCM_16BIT -> 2
            C.ENCODING_PCM_24BIT -> 3
            C.ENCODING_PCM_32BIT, C.ENCODING_PCM_FLOAT -> 4
            else -> 0
        }
        if (width == 0 || combs.isEmpty() || !active || input.remaining() % (width * channels) != 0) {
            // Nothing here can ring any longer.
            ringing = false
            return false
        }
        val frames = input.remaining() / (width * channels)
        when (encoding) {
            C.ENCODING_PCM_16BIT -> render(frames, { input.short / 32768f }) {
                output.putShort((it * 32768.0).roundToLong().coerceIn(-32768, 32767).toShort())
            }
            C.ENCODING_PCM_FLOAT -> render(frames, { input.float }) { output.putFloat(it) }
            C.ENCODING_PCM_24BIT -> render(frames, {
                ((input.get().toInt() and 0xFF) or ((input.get().toInt() and 0xFF) shl 8) or
                    (input.get().toInt() shl 16)) / 8388608f
            }) {
                val sample = (it * 8388608.0).roundToLong().coerceIn(-8388608, 8388607).toInt()
                output.put(sample.toByte())
                output.put((sample shr 8).toByte())
                output.put((sample shr 16).toByte())
            }
            else -> render(frames, { (input.int / 2147483648.0).toFloat() }) {
                output.putInt((it * 2147483648.0).roundToLong().coerceIn(-2147483648L, 2147483647L).toInt())
            }
        }
        return true
    }

    private inline fun render(frames: Int, read: () -> Float, write: (Float) -> Unit) {
        val target = wanted
        val angle = (target?.mix ?: 0.0) * PI / 2
        val targetDry = cos(angle).toFloat()
        val targetFeedback = target?.let { (0.7 + 0.28 * it.size).toFloat() } ?: feedback
        // A longer room piles up more sound; this keeps every size about as
        // loud as the song itself.
        val targetWet = (sin(angle) * WET * sqrt(1.0 - targetFeedback * targetFeedback)).toFloat()
        // The low-pass keeps its cutoff at every sample rate.
        val targetSoftness = target?.let { (it.damping * 0.4).pow(TUNED_RATE / rate).toFloat() } ?: softness
        if (!ringing) {
            // The room fades in, already in its shape.
            feedback = targetFeedback
            softness = targetSoftness
            ringing = true
        }
        val ears = combs.size
        val heard = frame
        repeat(frames) {
            dry += (targetDry - dry) * slide
            wet += (targetWet - wet) * slide
            feedback += (targetFeedback - feedback) * slide
            softness += (targetSoftness - softness) * slide
            var sum = 0f
            for (ear in 0 until ears) {
                val value = read()
                heard[ear] = if (value.isFinite()) value else 0f
                sum += heard[ear]
            }
            // One source in the room for both ears. The offset far below
            // hearing keeps the tail out of the slow denormal numbers.
            val source = sum * (2f / ears) * INPUT + 1e-18f
            var peak = 0f
            for (ear in 0 until ears) {
                var room = 0f
                for (line in combs[ear]) {
                    val samples = line.samples
                    val late = samples[line.position]
                    line.store = late + (line.store - late) * softness
                    samples[line.position] = source + line.store * feedback
                    if (++line.position == samples.size) line.position = 0
                    room += late
                }
                for (line in passes[ear]) {
                    val samples = line.samples
                    val late = samples[line.position]
                    samples[line.position] = room + late * 0.5f
                    room = late - room
                    if (++line.position == samples.size) line.position = 0
                }
                heard[ear] = heard[ear] * dry + room * wet
                peak = max(peak, abs(heard[ear]))
            }
            // Song and room together can pass full scale: one gain for both
            // ears, instant attack and a 60 ms release, as the equalizer has.
            val room = if (peak > CEILING) CEILING / peak else 1f
            peakGain = if (room < peakGain) room else peakGain + (room - peakGain) * peakRelease
            for (ear in 0 until ears) write(heard[ear] * peakGain)
        }
        if (target == null && wet < SILENT && peakGain > 0.9999f) reset()
    }

    private companion object {
        /** Delay lengths in samples at [TUNED_RATE]; the right ear's are [SPREAD] longer. */
        val COMBS = intArrayOf(1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617)
        val PASSES = intArrayOf(556, 441, 341, 225)
        const val SPREAD = 23
        const val TUNED_RATE = 44100.0

        /** What goes into the combs, and what comes back at a full mix. */
        const val INPUT = 0.015f
        const val WET = 2.25
        const val SILENT = 1e-4f
        val CEILING = EqualizerSettings.PEAK_CEILING.toFloat()
    }
}
