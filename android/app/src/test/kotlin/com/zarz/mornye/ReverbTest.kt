package com.zarz.mornye

import androidx.media3.common.C
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ReverbTest {
    private val off = mapOf("enabled" to false)

    private fun room(mix: Double = 0.4, size: Double = 0.8, damping: Double = 0.4): Map<String, Any?> =
        mapOf("enabled" to true, "mix" to mix, "size" to size, "damping" to damping)

    private fun buffer(size: Int) = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder())

    /** Interleaved float [samples] through [dsp], or null when it leaves them alone. */
    private fun play(dsp: ReverbDsp, samples: FloatArray): FloatArray? {
        val input = buffer(samples.size * 4)
        samples.forEach { input.putFloat(it) }
        input.flip()
        val output = buffer(samples.size * 4)
        if (!dsp.process(input, output, C.ENCODING_PCM_FLOAT)) {
            assertEquals("Nothing is read", samples.size * 4, input.remaining())
            return null
        }
        assertEquals(0, input.remaining())
        output.flip()
        return FloatArray(samples.size) { output.getFloat() }
    }

    /** One loud frame, then silence. */
    private fun clap(frames: Int, channels: Int = 2) = FloatArray(frames * channels) { if (it < channels) 0.9f else 0f }

    private fun energy(samples: FloatArray, from: Int, until: Int): Double {
        var sum = 0.0
        for (index in from until until) sum += samples[index].toDouble() * samples[index]
        return sqrt(sum / (until - from))
    }

    /** Seconds until the tail of a clap has fallen by 60 dB. */
    private fun length(dsp: ReverbDsp, rate: Int): Double {
        val step = rate / 20
        val tail = play(dsp, clap(rate * 12))!!
        val start = energy(tail, step * 2 * 2, step * 3 * 2)
        for (part in 3 until 240) {
            if (energy(tail, step * part * 2, step * (part + 1) * 2) < start / 1000) return part / 20.0
        }
        return 12.0
    }

    @Test
    fun configurationIsChecked() {
        assertNull(ReverbSettings.parse(off))
        assertNull(ReverbSettings.parse(room(mix = 0.0)))
        assertEquals(ReverbSettings(0.4, 0.8, 0.4), ReverbSettings.parse(room()))
        for (bad in listOf(1.1, -0.1, Double.NaN, null, "1")) {
            assertThrows(IllegalStateException::class.java) { ReverbSettings.parse(room() + ("size" to bad)) }
        }
    }

    @Test
    fun offLeavesTheSongAlone() {
        val dsp = ReverbDsp()
        dsp.prepare(48000, 2)
        assertFalse(dsp.active)
        assertNull(play(dsp, clap(1000)))
        dsp.configure(off)
        assertNull(play(dsp, clap(1000)))
    }

    @Test
    fun aClapRingsOnAndFades() {
        for (rate in listOf(44100, 48000, 96000, 192000)) {
            val dsp = ReverbDsp()
            dsp.prepare(rate, 2)
            dsp.configure(room())
            val length = length(dsp, rate)
            assertTrue("$rate Hz: $length s", length in 1.0..4.0)
        }
    }

    @Test
    fun aLargerRoomRingsLonger() {
        fun measure(size: Double, damping: Double): Double {
            val dsp = ReverbDsp()
            dsp.prepare(44100, 2)
            dsp.configure(room(size = size, damping = damping))
            return length(dsp, 44100)
        }
        val small = measure(0.2, 0.4)
        val large = measure(0.9, 0.4)
        assertTrue("$small and $large", large > small * 1.8)
    }

    /** How much of the late tail is treble, from one sample to the next. */
    private fun brightness(damping: Double, rate: Int = 44100): Double {
        val dsp = ReverbDsp()
        dsp.prepare(rate, 1)
        dsp.configure(room(damping = damping))
        val tail = play(dsp, clap(rate, 1))!!
        val steps = FloatArray(tail.size - 1) { tail[it + 1] - tail[it] }
        return energy(steps, rate / 2, rate - 1) / energy(tail, rate / 2, rate - 1)
    }

    @Test
    fun dampingTakesTheTrebleFirst() {
        assertTrue(brightness(0.0) > brightness(0.4) * 1.3)
        assertTrue(brightness(0.4) > brightness(1.0) * 1.3)
    }

    @Test
    fun everyRoomIsAboutAsLoudAsTheSong() {
        val random = java.util.Random(1)
        var held = 0.0
        val song = FloatArray(44100 * 4 * 2)
        for (frame in 0 until song.size / 2) {
            held = held * 0.98 + random.nextGaussian() * 0.01
            song[frame * 2] = held.toFloat()
            song[frame * 2 + 1] = held.toFloat()
        }
        val half = song.size / 2
        for (size in listOf(0.0, 0.5, 1.0)) {
            val dsp = ReverbDsp()
            dsp.prepare(44100, 2)
            dsp.configure(room(mix = 1.0, size = size))
            val ratio = energy(play(dsp, song)!!, half, song.size) / energy(song, half, song.size)
            assertTrue("size $size: $ratio", ratio in 0.6..1.6)
        }
    }

    @Test
    fun theEarsHearDifferentRooms() {
        val dsp = ReverbDsp()
        dsp.prepare(48000, 2)
        dsp.configure(room())
        val tail = play(dsp, clap(48000))!!
        var apart = 0.0
        for (frame in 10000 until 20000) apart += abs(tail[frame * 2] - tail[frame * 2 + 1])
        assertTrue(apart > 0)
        // A mono song keeps its one channel.
        dsp.prepare(48000, 1)
        assertTrue(energy(play(dsp, clap(48000, 1))!!, 10000, 20000) > 0)
    }

    @Test
    fun aFullScaleSongStaysBelowTheCeiling() {
        for (mix in listOf(0.1, 0.5, 1.0)) {
            val dsp = ReverbDsp()
            dsp.prepare(48000, 2)
            dsp.configure(room(mix = mix, size = 1.0, damping = 0.0))
            val loud = FloatArray(48000 * 2 * 4) { (sin(2 * PI * 220 * (it / 2) / 48000)).toFloat() }
            val played = play(dsp, loud)!!
            assertTrue(played.all { it.isFinite() && abs(it) <= 0.945f })
        }
        // Nothing a file can hold breaks it.
        val dsp = ReverbDsp()
        dsp.prepare(48000, 2)
        dsp.configure(room())
        play(dsp, floatArrayOf(Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY, 0f))
        assertTrue(play(dsp, clap(48000))!!.all { it.isFinite() })
    }

    @Test
    fun switchingItDoesNotClick() {
        val dsp = ReverbDsp()
        dsp.prepare(48000, 2)
        fun hum(from: Int, frames: Int) =
            FloatArray(frames * 2) { (0.3 * sin(2 * PI * 110 * (from + it / 2) / 48000)).toFloat() }
        var last = 0f
        var step = 0f
        var from = 0
        fun run(frames: Int) {
            val part = hum(from, frames)
            for ((index, value) in (play(dsp, part) ?: part).withIndex()) {
                if (index % 2 == 1) continue
                step = maxOf(step, abs(value - last))
                last = value
            }
            from += frames
        }
        run(4800)
        val own = step
        dsp.configure(room(mix = 0.8))
        run(24000)
        dsp.configure(room(mix = 0.2, size = 0.1, damping = 1.0))
        run(24000)
        dsp.configure(off)
        assertTrue("It fades before it leaves", dsp.active)
        run(48000)
        assertTrue("$step against $own", step < own * 3)
        assertFalse(dsp.active)
        assertNull(play(dsp, hum(from, 100)))
    }

    @Test
    fun theRoomRunsOnIntoTheNextSongButNotAcrossASeek() {
        val dsp = ReverbDsp()
        dsp.prepare(48000, 2)
        dsp.configure(room())
        play(dsp, clap(4800))
        dsp.prepare(48000, 2)
        assertTrue(energy(play(dsp, FloatArray(9600))!!, 0, 9600) > 1e-5)
        dsp.reset()
        assertTrue(energy(play(dsp, FloatArray(9600))!!, 0, 9600) < 1e-12)
        // Another format starts over.
        play(dsp, clap(4800))
        dsp.prepare(44100, 2)
        assertTrue(energy(play(dsp, FloatArray(9600))!!, 0, 9600) < 1e-12)
    }

    @Test
    fun surroundAndUnknownPcmPassUntouched() {
        val dsp = ReverbDsp()
        dsp.configure(room())
        dsp.prepare(48000, 6)
        assertNull(play(dsp, clap(100, 6)))
        dsp.prepare(48000, 2)
        assertFalse(dsp.process(buffer(16), buffer(16), C.ENCODING_INVALID))
    }

    @Test
    fun everyPcmFormatPlaysTheSameRoom() {
        val samples = FloatArray(9600) { if (it < 200) (0.5 * sin(it / 9.0)).toFloat() else 0f }
        fun fresh() = ReverbDsp().apply {
            prepare(48000, 2)
            configure(room())
        }
        val wanted = play(fresh(), samples)!!
        fun check(encoding: Int, width: Int, step: Float, write: ByteBuffer.(Float) -> Unit, read: ByteBuffer.() -> Float) {
            val input = buffer(samples.size * width)
            samples.forEach { input.write(it) }
            input.flip()
            val output = buffer(samples.size * width)
            assertTrue(fresh().process(input, output, encoding))
            output.flip()
            assertArrayEquals(wanted, FloatArray(samples.size) { output.read() }, step)
        }
        check(C.ENCODING_PCM_16BIT, 2, 1e-3f, { putShort((it * 32767).toInt().toShort()) }) { short / 32768f }
        check(C.ENCODING_PCM_32BIT, 4, 1e-5f, { putInt((it * 2147483000.0).toInt()) }) { (int / 2147483648.0).toFloat() }
        check(C.ENCODING_PCM_24BIT, 3, 1e-5f, {
            val value = (it * 8388607.0).toInt()
            put(value.toByte())
            put((value shr 8).toByte())
            put((value shr 16).toByte())
        }) {
            ((get().toInt() and 0xFF) or ((get().toInt() and 0xFF) shl 8) or (get().toInt() shl 16)) / 8388608f
        }
        assertNotEquals(0f, wanted[9599])
    }
}
