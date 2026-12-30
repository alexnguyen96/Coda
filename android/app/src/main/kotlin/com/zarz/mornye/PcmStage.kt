package com.zarz.mornye

import java.nio.ByteBuffer

/**
 * An effect of the app's own on decoded PCM, on its way into the output (see
 * [ParametricEqualizerSink]). Everything here runs on the playback thread.
 */
internal interface PcmStage {
    /** False leaves the PCM as it is, without a copy. */
    val active: Boolean

    /** A stream of this format starts. */
    fun prepare(sampleRate: Int, channelCount: Int)

    /** A seek breaks continuity. */
    fun reset()

    /**
     * Writes the processed frames of [input] to [output], which has room for
     * them. Returns false, with nothing read, when the stage is off or
     * cannot read [encoding].
     */
    fun process(input: ByteBuffer, output: ByteBuffer, encoding: Int): Boolean
}
