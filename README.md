# Fast Captions

Live English captions for Mac calls and videos. Only the dim words can change.

![Clicking speaker 2, typing Leo and pressing Return in Fast Captions](demo.gif)

Click a speaker label, type a name or initials and press **Return**. Numbers are dim. Names turn bold after two fresh voice matches. If someone gets two numbers, give both the same name. To change a saved name everywhere, right-click and choose **Rename saved speaker**.

Select **Parakeet (Local)** to transcribe and identify speakers on your Mac without an API key or hourly fee. The first use downloads about 1.4 GB. With **Both**, Parakeet transcribes the microphone and system audio separately. Recordings still mix them into one audio file.

Only the selected provider receives audio. [Soniox v6](https://soniox.com/pricing) costs about US$0.12/hour and [doesn't store live audio or transcripts](https://docs.soniox.com/security-and-privacy). [ElevenLabs Scribe v3 Live](https://elevenlabs.io/pricing/api) costs US$0.22/hour and [logs sessions by default](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime).

Fast Captions starts with system audio only. If you select **Microphone** or **Both**, muting your call doesn't mute the microphone in Fast Captions. Ask before transcribing a call.

## Setup

On Apple silicon with macOS 15 or later, run `xcode-select --install`, then [install Imp and MacMage](https://github.com/AnswerDotAI/macmage#install). For cloud captions, export `SONIOX_API_KEY` or `ELEVENLABS_API_KEY` in your Bash login shell. Fast Captions defaults to Soniox and remembers your choice.

```bash
git clone https://github.com/kafkasl/fastcaptions.git ~/fastcaptions
make -C ~/fastcaptions
Imp --grant screen
Imp --grant microphone
macmage --install
```

Add this to `~/.config/macmage/config.py`:

```python
import asyncio
from macmage import mage

@mage(keys='ctrl-opt-s')
async def captions():
    proc = await asyncio.create_subprocess_exec('/bin/bash', '-lc', 'exec make -s -C ~/fastcaptions toggle')
    await proc.wait()
```

Press **Control-Option-S** to start or stop captions. Click the input name to switch for this session, or choose **Default Input** in the gear menu for future sessions. Click the provider name to switch models. Run `make -C ~/fastcaptions` again after updating.

Click the circle beside **×** to record. Click the red stop button to save M4A audio (64 kbps AAC) and SRT subtitles with speaker labels in `~/Music/recordings/`. Both filenames include the start time and duration. Closing Fast Captions, switching input or provider, or disconnecting also finishes the recording.

Fast Captions automatically saves voice profiles, including unnamed ones, in `$XDG_CONFIG_HOME/fastcaptions/` (default `~/.config/fastcaptions/`). Matching runs on your Mac. Profiles contain no audio or transcripts. Right-click a label to forget that speaker.

To collect speaker corrections on this Mac, run `defaults write LiveSubtitles saveCorrections -bool true` and reopen Fast Captions. Changing a label saves a short audio clip and appends the correction, timing and available voice match data to `corrections/corrections.jsonl` beside your profiles. Use `false` to stop collecting. Forgetting a voice doesn't delete examples.
