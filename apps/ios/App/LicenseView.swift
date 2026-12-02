import SwiftUI

enum SourceLicense {
    static let text = """
    MIT License

    Copyright (c) 2026 Hackmamba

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
    """

    static var paragraphs: [String] {
        text.components(separatedBy: "\n\n").map { $0.replacingOccurrences(of: "\n", with: " ") }
    }
}

struct LicenseView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Mural 在开源项目的基础上修改而来，原项目以 MIT 许可发布。以下是许可原文。")
                    .font(.subheadline)
                    .foregroundStyle(MuralColor.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(SourceLicense.paragraphs.enumerated()), id: \.offset) { paragraph in
                        Text(verbatim: paragraph.element)
                            .environment(\.locale, Locale(identifier: "en"))
                    }
                    .accessibilityIdentifier("license-text")
                }
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .muralCard(MuralColor.paper, cornerRadius: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(MuralColor.cream)
        .foregroundStyle(MuralColor.ink)
        .navigationTitle("开源许可").navigationBarTitleDisplayMode(.inline)
    }
}
