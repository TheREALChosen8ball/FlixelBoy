package;

#if lime_openal
import lime.media.openal.AL;
import lime.media.openal.ALBuffer;
import lime.media.openal.ALSource;
import lime.utils.Int16Array;
#end
import hardware.Apu;

/**
 * Streams the APU's samples to the sound card with an OpenAL buffer queue
 * (one buffer per emulated frame).
 *
 * Resizing or dragging the window stalls the main loop, so the queue runs dry
 * and the source stops. `update()` rewinds a stopped source so that it can fill
 * its cushion again and resume.
 */
class AudioOutput
{
    static inline var BUFFERS = 10;
    /** Buffers we try to keep queued (about 70 ms of latency). */
    static inline var TARGET = 4;

    var apu:Apu;

    #if lime_openal
    var source:ALSource;
    var free:Array<ALBuffer> = [];
    var all:Array<ALBuffer> = [];
    var queued:Int = 0;
    #end

    public function new(apu:Apu)
    {
        this.apu = apu;
        #if lime_openal
        openDevice();
        if (all.length == 0) trace("No audio device available; running silent.");
        #else
        trace("This target has no OpenAL support; running silent.");
        #end
    }

    #if lime_openal
    /** Create the OpenAL source and buffer pool. */
    function openDevice():Void
    {
        closeDevice();
        source = AL.createSource();
        if (source != null)
        {
            var made = AL.genBuffers(BUFFERS);
            if (made != null) all = made;
            free = all.copy();
        }
    }

    /** Drop the OpenAL objects tied to the current device/context. */
    function closeDevice():Void
    {
        if (source != null)
        {
            AL.sourceStop(source);
            AL.deleteSource(source);
            source = null;
        }
        if (all.length > 0)
        {
            AL.deleteBuffers(all);
            all = [];
        }
        free = [];
        queued = 0;
    }
    #end

    /** Queue the samples produced since the last call. */
    public function update(volume:Float):Void
    {
        var samples = apu.samples;
        #if lime_openal
        // Recreate the source and buffers if they are missing or invalid
        if (source == null || !AL.isSource(source)) openDevice();

        if (all.length > 0 && samples.length > 0)
        {
            var done:Int = AL.getSourcei(source, AL.BUFFERS_PROCESSED);
            if (done > 0)
            {
                for (buffer in AL.sourceUnqueueBuffers(source, done))
                {
                    free.push(buffer);
                    queued--;
                }
            }

            // A stopped source (the queue ran dry) reports every buffer queued
            // on it as already processed, so the cushion could never rebuild.
            // Rewinding returns it to the initial state, where they stay queued.
            var stopped:Int = AL.getSourcei(source, AL.SOURCE_STATE);
            if (stopped == AL.STOPPED) AL.sourceRewind(source);

            var buffer = free.pop();
            if (buffer != null) // otherwise we are far ahead: drop this chunk
            {
                var data = new Int16Array(samples.length);
                for (i in 0...samples.length) data[i] = samples[i];
                AL.bufferData(buffer, AL.FORMAT_STEREO16, data, samples.length * 2, apu.sampleRate);
                AL.sourceQueueBuffers(source, 1, [buffer]);
                queued++;
            }

            AL.sourcef(source, AL.GAIN, volume);
            // Start, or restart after running dry, once there is a cushion
            var state:Int = AL.getSourcei(source, AL.SOURCE_STATE);
            if (state != AL.PLAYING && queued >= TARGET) AL.sourcePlay(source);

            // The video rate and sound card clock never match exactly, so
            // nudge the sample rate by up to 0.5% to hold the queue steady.
            var error = (TARGET - queued) / TARGET;
            if (error > 1) error = 1;
            if (error < -1) error = -1;
            apu.rateScale = 1.0 + 0.005 * error;
        }
        #end
        samples.resize(0);
    }

    public function destroy():Void
    {
        #if lime_openal
        closeDevice();
        #end
    }
}
