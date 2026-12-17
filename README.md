# Fast Captions

Live English captions for Mac calls and videos. Only the dim words can change.

![Fast Captions showing a conversation as the window widens](demo.gif)

Fast Captions sends the selected audio to ElevenLabs at [US$0.22/hour](https://elevenlabs.io/pricing/api). ElevenLabs [logs sessions by default](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime). Ask before transcribing a call.

## Setup

On Apple silicon with macOS 15 or later, run `xcode-select --install`, then [install Imp and MacMage](https://github.com/AnswerDotAI/macmage#install). Export `ELEVENLABS_API_KEY` for Bash login shells.

```bash
git clone https://github.com/kafkasl/fastcaptions.git ~/fastcaptions
Imp --grant screen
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

Press **Control-Option-S** to start or stop captions. The first press builds the app. Click **System audio** to switch to **Microphone** or **Both**.

For microphone access, run `Imp --grant microphone`, then `macmage --install` and reopen captions. Muting a call doesn't mute Fast Captions.
