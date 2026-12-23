# 제3자 고지

톡톡은 새로 작성한 코드이고 외부 패키지에 의존하지 않는다. 아래는 참고한 오픈소스와 그 라이선스다.
Alfred 워크플로 `info.plist` 의 키 이름과 값의 뜻은 Alfred 공개 도움말과 GitHub 에 공개된 워크플로들을 참고했다.

## alpaca

- 저장소: https://github.com/jclem/alpaca (MIT)
- 참고한 것: Alfred 워크플로 `info.plist` 의 숫자 열거값 (스크립트 언어 번호, 이스케이프 비트, 인자 모드).
- 쓰는 곳: `Packages/ToktokCore/Sources/ToktokCore/Workflow/AlfredWorkflow.swift`, `AlfredTemplate.swift`

```
Copyright (c) 2019 Jonathan Clem

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
