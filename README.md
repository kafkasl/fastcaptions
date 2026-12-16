# Fast Captions

Live English captions for Mac calls and videos in a floating, resizable window. Only the dim words can change.

While running, Fast Captions sends **all system audio** to ElevenLabs, not your microphone. Get everyone's permission before transcribing a call. ElevenLabs [logs sessions by default](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime).

Scribe v3 Live costs [US$0.22 per hour](https://elevenlabs.io/pricing/api). Pause or close the window to stop streaming.

## Run on macOS 15 or later

Install Apple's command line tools with `xcode-select --install`. Save `export ELEVENLABS_API_KEY='your-key'` in `~/.secrets`, outside the repo.

```bash
chmod 600 ~/.secrets
git clone https://github.com/kafkasl/fastcaptions.git ~/fastcaptions
cd ~/fastcaptions
source ~/.secrets
make toggle
```

Allow your terminal under **System Settings > Privacy & Security > Screen & System Audio Recording**. Reopen the terminal if prompted.

## Control-Option-S with MacMage (optional)

On Apple silicon, [install Imp and MacMage](https://github.com/AnswerDotAI/macmage#install). Add this to `~/.config/macmage/config.py`:

```python
import asyncio
from macmage import mage

@mage(keys='ctrl-opt-s')
async def captions():
    proc = await asyncio.create_subprocess_exec('/bin/bash', '-c', 'source ~/.secrets && exec make -s -C ~/fastcaptions toggle')
    await proc.wait()
```

Run `Imp --grant screen`, allow Imp, then run `macmage --install` to restart MacMage. Press **Control-Option-S** to start or stop captions.
