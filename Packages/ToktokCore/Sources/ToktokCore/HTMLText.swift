/// HTML 의 글과 속성값
public enum HTMLText {
    /// `& < > "` 를 바꿔 적는다. 글자(`Character`)가 아니라 스칼라로 본다: 결합 문자가 붙은 `<` 는 다른 글자로 읽혀 그대로 빠져나간다.
    public static func escaped(_ text: String) -> String {
        // `UnicodeScalarView` 에 스칼라를 하나씩 쌓으면 긴 글에서 제곱으로 느려진다
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
