# Third-party notices

VoiceOS ships or downloads the following components. Each keeps its own licence.

| Component | How it reaches you | Licence |
|---|---|---|
| [whisper.cpp / ggml](https://github.com/ggml-org/whisper.cpp) (build b5907) | CPU binaries in the installer; CUDA build downloaded by the app on NVIDIA PCs from the official GitHub release | MIT |
| [NAudio](https://github.com/naudio/NAudio) | compiled into the app | MIT |
| [.NET runtime](https://github.com/dotnet/runtime) | bundled (self-contained) | MIT |
| [SDL2](https://www.libsdl.org/) | DLL in the whisper.cpp release | zlib |
| [Whisper models](https://github.com/openai/whisper) (ggml conversions from [huggingface.co/ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp)) | downloaded by the app on request | MIT |
| NVIDIA CUDA runtime (cuBLAS, cudart, NVRTC) | inside the whisper.cpp CUDA build, downloaded on request, never shipped by VoiceOS | NVIDIA CUDA EULA |
| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) by hexgrad (voice model and voices) | downloaded by the app on request, from Hugging Face | Apache-2.0 |
| [any-tts](https://github.com/TM9657/any-tts) (runs Kokoro, with its own phonemizer) | compiled into voiceos-speak.exe | MIT OR Apache-2.0 |
| [candle](https://github.com/huggingface/candle) by Hugging Face | compiled into voiceos-speak.exe | MIT OR Apache-2.0 |

voiceos-speak.exe also compiles in further open-source Rust crates (among them
cpal for audio output and lindera for text analysis); each crate states its
licence in its own `Cargo.toml`.

## whisper.cpp

```
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## NAudio

```
Copyright 2020 Mark Heath

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.


```

## OpenAI Whisper (model weights)

```
MIT License

Copyright (c) 2022 OpenAI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Kokoro-82M, any-tts, candle

Kokoro-82M is licensed under the Apache License, Version 2.0. any-tts and candle
are dual-licensed under the MIT License or the Apache License, Version 2.0, at
your option. The full text of the Apache License is at
<https://www.apache.org/licenses/LICENSE-2.0>; each project's own licence files
and copyright notices are in its repository, linked in the table above.
