# Fast Captions

Live English captions for Mac calls and videos. Only the dim words can change.

![Clicking speaker 2, typing Leo and pressing Return in Fast Captions](demo.gif)

Click a speaker number, type a name or initials, then press **Return**. If someone gets two numbers, give both the same name.

By default, Fast Captions sends system and microphone audio to ElevenLabs at [US$0.22/hour](https://elevenlabs.io/pricing/api). ElevenLabs [logs sessions by default](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime). Muting a call doesn’t mute Fast Captions. Ask before transcribing a call.

## Setup

On Apple silicon with macOS 15 or later, run `xcode-select --install`, then [install Imp and MacMage](https://github.com/AnswerDotAI/macmage#install). Export `ELEVENLABS_API_KEY` for Bash login shells.

```bash
git clone https://github.com/kafkasl/fastcaptions.git ~/fastcaptions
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

Press **Control-Option-S** to start or stop captions. The first press builds the app and downloads [CAM++](https://huggingface.co/FluidInference/campplus-coreml) (30 MB). Click **Both** to switch to **System audio** or **Microphone**.

Fast Captions automatically saves voice profiles, including unnamed ones, in `$XDG_CONFIG_HOME/fastcaptions/` (default `~/.config/fastcaptions/`). Matching runs on your Mac. Profiles contain no audio or transcripts. Right-click a label to forget that speaker.
