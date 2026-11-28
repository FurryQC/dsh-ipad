import Foundation

/// 内置的通用工具集合：生成 PPTX / DOCX、联网搜索、读网页、写代码文件。
///
/// 这些工具由 App 自己实现，不经过插件系统。`Tools` 负责把这里的 `specs` 与 `execute`
/// 汇总进对模型的工具清单；本文件不依赖任何 UI。
enum BuiltinTools {
    static let names = ["make_pptx", "make_docx", "web_search", "read_webpage", "write_code_file"]

    /// 判断某个工具名是否由本文件实现，供 `Tools.execute` 转发时使用。
    static func handles(_ name: String) -> Bool {
        names.contains(name)
    }

    // MARK: - 工具清单

    static var specs: [ToolSpec] {
        [
            spec(
                "make_pptx",
                "生成一个真正能被 PowerPoint 打开的 .pptx 演示文稿。适合做汇报材料、产品介绍、课程幻灯片。",
                ["path": ("string", "输出文件路径，相对工作目录，例如 slides/demo.pptx；没写扩展名会自动补 .pptx。"),
                 "title": ("string", "演示文稿标题。"),
                 "slides": ("string", "JSON 数组字符串，每个元素形如 {\"heading\": \"页标题\", \"bullets\": [\"要点 1\", \"要点 2\"]}。")],
                required: ["path", "title", "slides"]
            ),
            spec(
                "make_docx",
                "生成一个真正能被 Word 打开的 .docx 文档。适合写报告、说明、长文。",
                ["path": ("string", "输出文件路径，相对工作目录，例如 docs/report.docx；没写扩展名会自动补 .docx。"),
                 "title": ("string", "文档标题，会作为一级标题。"),
                 "paragraphs": ("string", "正文段落：JSON 字符串数组，或直接按换行分隔的纯文本。")],
                required: ["path", "title", "paragraphs"]
            ),
            spec(
                "web_search",
                "用 DuckDuckGo 搜网页，返回标题和链接。想知道某个东西的最新信息、找资料时用。",
                ["query": ("string", "搜索关键词。"),
                 "max_results": ("integer", "返回几条结果，默认 5，最多 20。")],
                required: ["query"]
            ),
            spec(
                "read_webpage",
                "抓取一个网页的正文文本（去掉脚本、样式和标签）。拿到搜索结果后想读全文时用。",
                ["url": ("string", "网页地址，必须能公网访问。"),
                 "max_chars": ("integer", "最多返回多少字符，默认 8000，范围 500 到 60000。")],
                required: ["url"]
            ),
            spec(
                "write_code_file",
                "把一段代码写到工作目录里的文件。适合生成 HTML 页面、Swift/Python/JS/Kotlin 源文件。",
                ["path": ("string", "目标文件路径，相对工作目录；没写扩展名时按 language 自动补。"),
                 "language": ("string", "语言标识：swift、html、js、py、kt 之一。"),
                 "code": ("string", "完整的代码文本。")],
                required: ["path", "language", "code"]
            ),
        ]
    }

    /// 与 `Tools` 内部的同名助手保持一致的构造方式：属性用 (类型, 说明) 的二元组描述。
    private static func spec(_ name: String, _ description: String,
                             _ properties: [String: (String, String)],
                             required: [String]) -> ToolSpec {
        var props: [String: ToolProperty] = [:]
        for (key, value) in properties {
            props[key] = ToolProperty(type: value.0, description: value.1)
        }
        let parameters = ToolParameters(type: "object", properties: props, required: required)
        return ToolSpec(type: "function",
                        function: ToolSpecFunction(name: name, description: description, parameters: parameters))
    }

    // MARK: - 执行

    /// 执行一个内置工具。未知工具名抛 `ToolFailure`；其余失败按 `Tools.execute` 的惯例
    /// 返回「错误：…」文本，让模型能看到原因并自己纠正参数。
    static func execute(name: String, arguments: String) async throws -> String {
        guard names.contains(name) else {
            throw ToolFailure.message("错误：没有名为 \(name) 的内置工具。可用工具：\(names.joined(separator: ", "))")
        }
        do {
            let args = try parseArguments(arguments)
            switch name {
            case "make_pptx":       return try makePPTX(args)
            case "make_docx":       return try makeDOCX(args)
            case "web_search":      return try await webSearch(args)
            case "read_webpage":    return try await readWebpage(args)
            case "write_code_file": return try writeCodeFile(args)
            default:
                throw ToolFailure.message("错误：没有名为 \(name) 的内置工具。")
            }
        } catch {
            return errorMessage(error)
        }
    }

    private static func errorMessage(_ error: Error) -> String {
        if let failure = error as? ToolFailure {
            switch failure {
            case .message(let text):
                return text.hasPrefix("错误：") ? text : "错误：" + text
            }
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.hasPrefix("错误：") ? text : "错误：" + text
    }

    // MARK: - 参数解析

    private static func parseArguments(_ raw: String) throws -> [String: Any] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [:] }
        guard let data = text.data(using: .utf8) else {
            throw ToolFailure.message("工具参数不是合法的 UTF-8")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ToolFailure.message("工具参数不是合法 JSON：\(text.prefix(200))")
        }
        guard let dict = object as? [String: Any] else {
            throw ToolFailure.message("工具参数必须是 JSON 对象")
        }
        return dict
    }

    private static func string(_ args: [String: Any], _ key: String, fallback: String? = nil) throws -> String {
        if let value = args[key] as? String { return value }
        if let fallback = fallback { return fallback }
        throw ToolFailure.message("缺少参数 \(key)")
    }

    private static func intValue(_ args: [String: Any], _ key: String, fallback: Int) -> Int {
        if let value = args[key] as? Int { return value }
        if let value = args[key] as? Double { return Int(value) }
        if let value = args[key] as? String, let parsed = Int(value) { return parsed }
        return fallback
    }

    // MARK: - 生成 PPTX

    private static func makePPTX(_ args: [String: Any]) throws -> String {
        let title = (try? string(args, "title", fallback: "")) ?? ""
        let path = try string(args, "path")
        let slidesRaw = (try? string(args, "slides", fallback: "")) ?? ""
        var slides = try parseSlides(slidesRaw)
        if slides.isEmpty {
            let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
            slides = [(heading.isEmpty ? "演示文稿" : heading, [])]
        }
        let entries = pptxEntries(slides: slides)
        let data = makeZip(entries)
        let url = try writeData(data, to: path, appendingExtension: "pptx")
        let shown = Workspace.relativePath(of: url)
        return "已生成 \(shown)（\(slides.count) 页）"
    }

    private static func parseSlides(_ raw: String) throws -> [(String, [String])] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [] }
        guard let data = text.data(using: .utf8) else {
            throw ToolFailure.message("slides 不是合法的 UTF-8")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ToolFailure.message("slides 不是合法 JSON：\(text.prefix(200))")
        }
        guard let array = object as? [Any] else {
            throw ToolFailure.message("slides 必须是 JSON 数组，例如 [{\"heading\":\"标题\",\"bullets\":[\"要点\"]}]")
        }
        var slides: [(String, [String])] = []
        for element in array {
            if let dict = element as? [String: Any] {
                let heading = (dict["heading"] as? String) ?? ""
                var bullets: [String] = []
                if let list = dict["bullets"] as? [Any] {
                    for item in list {
                        if let text = item as? String, !text.isEmpty { bullets.append(text) }
                    }
                } else if let text = dict["bullets"] as? String {
                    bullets = text.components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                }
                slides.append((heading, bullets))
            } else if let text = element as? String {
                slides.append((text, []))
            }
        }
        return slides
    }

    private static func pptxEntries(slides: [(String, [String])]) -> [ZipEntry] {
        var entries: [ZipEntry] = []
        entries.append(ZipEntry(name: "[Content_Types].xml", data: utf8(pptxContentTypes(slideCount: slides.count))))
        entries.append(ZipEntry(name: "_rels/.rels", data: utf8(pptxPackageRels)))
        entries.append(ZipEntry(name: "ppt/presentation.xml", data: utf8(pptxPresentationXML(slideCount: slides.count))))
        entries.append(ZipEntry(name: "ppt/_rels/presentation.xml.rels", data: utf8(pptxPresentationRels(slideCount: slides.count))))
        entries.append(ZipEntry(name: "ppt/slideMasters/slideMaster1.xml", data: utf8(pptxSlideMasterXML)))
        entries.append(ZipEntry(name: "ppt/slideMasters/_rels/slideMaster1.xml.rels", data: utf8(pptxSlideMasterRels)))
        entries.append(ZipEntry(name: "ppt/slideLayouts/slideLayout1.xml", data: utf8(pptxSlideLayoutXML)))
        entries.append(ZipEntry(name: "ppt/slideLayouts/_rels/slideLayout1.xml.rels", data: utf8(pptxSlideLayoutRels)))
        entries.append(ZipEntry(name: "ppt/theme/theme1.xml", data: utf8(pptxThemeXML)))
        for (index, slide) in slides.enumerated() {
            entries.append(ZipEntry(name: "ppt/slides/slide\(index + 1).xml", data: utf8(slideXML(heading: slide.0, bullets: slide.1))))
            entries.append(ZipEntry(name: "ppt/slides/_rels/slide\(index + 1).xml.rels", data: utf8(pptxSlideRels)))
        }
        return entries
    }

    private static func pptxContentTypes(slideCount: Int) -> String {
        var overrides = ""
        for index in 1...max(1, slideCount) {
            overrides += "<Override PartName=\"/ppt/slides/slide\(index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/><Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/><Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>\(overrides)</Types>
        """
    }

    private static func pptxPresentationXML(slideCount: Int) -> String {
        var slideIds = ""
        for index in 0..<slideCount {
            slideIds += "<p:sldId id=\"\(256 + index)\" r:id=\"rId\(index + 2)\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst>\(slideIds)</p:sldIdLst><p:sldSz cx="12192000" cy="6858000" type="screen16x9"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """
    }

    private static func pptxPresentationRels(slideCount: Int) -> String {
        var rels = "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"
        for index in 0..<slideCount {
            rels += "<Relationship Id=\"rId\(index + 2)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(index + 1).xml\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """
    }

    private static func slideXML(heading: String, bullets: [String]) -> String {
        let titleText = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownTitle = titleText.isEmpty ? " " : xmlEscape(titleText)
        var paragraphs = ""
        if bullets.isEmpty {
            paragraphs = "<a:p><a:endParaRPr lang=\"zh-CN\" dirty=\"0\"/></a:p>"
        } else {
            for bullet in bullets {
                paragraphs += "<a:p><a:pPr marL=\"228600\" indent=\"-228600\"><a:buFont typeface=\"Arial\"/><a:buChar char=\"&#8226;\"/></a:pPr><a:r><a:rPr lang=\"zh-CN\" altLang=\"en-US\" sz=\"1800\" dirty=\"0\"/><a:t>\(xmlEscape(bullet))</a:t></a:r></a:p>"
            }
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr><p:sp><p:nvSpPr><p:cNvPr id="2" name="标题 1"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="838200" y="365125"/><a:ext cx="10515600" cy="1325563"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr wrap="square" rtlCol="0" anchor="t"/><a:lstStyle/><a:p><a:r><a:rPr lang="zh-CN" altLang="en-US" sz="3200" dirty="0"/><a:t>\(shownTitle)</a:t></a:r></a:p></p:txBody></p:sp><p:sp><p:nvSpPr><p:cNvPr id="3" name="正文 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="838200" y="1825625"/><a:ext cx="10515600" cy="4351337"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr wrap="square" rtlCol="0" anchor="t"/><a:lstStyle/>\(paragraphs)</p:txBody></p:sp></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
        """
    }

    private static let pptxPackageRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/></Relationships>
    """

    private static let pptxSlideMasterXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle><a:lvl1pPr algn="l"><a:defRPr sz="3200"/></a:lvl1pPr></p:titleStyle><p:bodyStyle><a:lvl1pPr marL="0" indent="0"><a:defRPr sz="1800"/></a:lvl1pPr></p:bodyStyle><p:otherStyle><a:defPPr><a:defRPr lang="zh-CN"/></a:defPPr></p:otherStyle></p:txStyles></p:sldMaster>
    """

    private static let pptxSlideMasterRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/></Relationships>
    """

    private static let pptxSlideLayoutXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="obj" preserve="1"><p:cSld name="内容页"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
    """

    private static let pptxSlideLayoutRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/></Relationships>
    """

    private static let pptxSlideRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/></Relationships>
    """

    private static let pptxThemeXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="DSH"><a:themeElements><a:clrScheme name="DSH"><a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1><a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="44546A"/></a:dk2><a:lt2><a:srgbClr val="E7E6E6"/></a:lt2><a:accent1><a:srgbClr val="4472C4"/></a:accent1><a:accent2><a:srgbClr val="ED7D31"/></a:accent2><a:accent3><a:srgbClr val="A5A5A5"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4><a:accent5><a:srgbClr val="5B9BD5"/></a:accent5><a:accent6><a:srgbClr val="70AD47"/></a:accent6><a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink></a:clrScheme><a:fontScheme name="DSH"><a:majorFont><a:latin typeface="Calibri Light"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="DSH"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:tint val="50000"/></a:schemeClr></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="6350" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="12700" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="19050" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:tint val="95000"/></a:schemeClr></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:shade val="95000"/></a:schemeClr></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>
    """

    // MARK: - 生成 DOCX

    private static func makeDOCX(_ args: [String: Any]) throws -> String {
        let title = try string(args, "title")
        let path = try string(args, "path")
        let paragraphsRaw = (try? string(args, "paragraphs", fallback: "")) ?? ""
        let paragraphs = splitParagraphs(paragraphsRaw)
        let entries = docxEntries(title: title, paragraphs: paragraphs)
        let data = makeZip(entries)
        let url = try writeData(data, to: path, appendingExtension: "docx")
        let shown = Workspace.relativePath(of: url)
        return "已生成 \(shown)（\(paragraphs.count) 段正文）"
    }

    private static func splitParagraphs(_ raw: String) -> [String] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [] }
        if text.hasPrefix("["), let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: []),
           let array = object as? [Any] {
            return array.compactMap { $0 as? String }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func docxEntries(title: String, paragraphs: [String]) -> [ZipEntry] {
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = ""
        if !heading.isEmpty {
            body += "<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr><w:r><w:t xml:space=\"preserve\">\(xmlEscape(heading))</w:t></w:r></w:p>"
        }
        for paragraph in paragraphs {
            body += "<w:p><w:r><w:t xml:space=\"preserve\">\(xmlEscape(paragraph))</w:t></w:r></w:p>"
        }
        if body.isEmpty {
            body = "<w:p><w:r><w:t xml:space=\"preserve\">（空文档）</w:t></w:r></w:p>"
        }
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        return [
            ZipEntry(name: "[Content_Types].xml", data: utf8(docxContentTypes)),
            ZipEntry(name: "_rels/.rels", data: utf8(docxPackageRels)),
            ZipEntry(name: "word/document.xml", data: utf8(document)),
            ZipEntry(name: "word/_rels/document.xml.rels", data: utf8(docxDocumentRels)),
            ZipEntry(name: "word/styles.xml", data: utf8(docxStylesXML)),
        ]
    }

    private static let docxContentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>
    """

    private static let docxPackageRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
    """

    private static let docxDocumentRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """

    private static let docxStylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts ascii="Calibri" hAnsi="Calibri" eastAsia="PingFang SC"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault/></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style></w:styles>
    """

    // MARK: - 联网搜索 / 读网页

    private static func webSearch(_ args: [String: Any]) async throws -> String {
        let query = try string(args, "query").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { throw ToolFailure.message("query 不能为空") }
        let limit = max(1, min(20, intValue(args, "max_results", fallback: 5)))
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else {
            throw ToolFailure.message("搜索词无法编码进 URL")
        }
        let data = try await fetchData(url: url)
        let html = decodeText(data)
        let results = searchResults(in: html, limit: limit)
        if results.isEmpty {
            return "错误：没有解析到搜索结果（页面可能改版或被限流），可以换个关键词或直接用 read_webpage 打开已知网址。"
        }
        var lines: [String] = []
        for (index, item) in results.enumerated() {
            lines.append("\(index + 1). \(item.0) — \(item.1)")
        }
        return lines.joined(separator: "\n")
    }

    private static func searchResults(in html: String, limit: Int) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: "<a([^>]*result__a[^>]*)>(.*?)</a>",
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var results: [(String, String)] = []
        regex.enumerateMatches(in: html, options: [], range: range) { match, _, stop in
            guard let match = match, match.numberOfRanges >= 3 else { return }
            guard let attributesRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html) else { return }
            let attributes = String(html[attributesRange])
            let title = plainText(String(html[titleRange]))
            guard !title.isEmpty else { return }
            guard let href = attributeValue("href", in: attributes),
                  let url = resolveSearchLink(href) else { return }
            if !results.contains(where: { $0.1 == url }) {
                results.append((title, url))
            }
            if results.count >= limit {
                stop.pointee = true
            }
        }
        return results
    }

    private static func attributeValue(_ name: String, in attributes: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: name + "\\s*=\\s*\"([^\"]*)\"",
                                                   options: [.caseInsensitive]) else { return nil }
        let range = NSRange(attributes.startIndex..<attributes.endIndex, in: attributes)
        guard let match = regex.firstMatch(in: attributes, options: [], range: range) else { return nil }
        guard let found = Range(match.range(at: 1), in: attributes) else { return nil }
        return decodeEntities(String(attributes[found]))
    }

    private static func resolveSearchLink(_ href: String) -> String? {
        var value = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") {
            value = "https:" + value
        }
        if let marker = value.range(of: "uddg=") {
            let rest = String(value[marker.upperBound...])
            let encoded = rest.split(separator: "&").first.map(String.init) ?? rest
            if let decoded = encoded.removingPercentEncoding {
                value = decoded
            }
        }
        if value.hasPrefix("/") {
            value = "https://duckduckgo.com" + value
        }
        guard value.hasPrefix("http://") || value.hasPrefix("https://") else { return nil }
        if value.contains("duckduckgo.com/y.js") { return nil }
        return value
    }

    private static func readWebpage(_ args: [String: Any]) async throws -> String {
        let raw = try string(args, "url").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { throw ToolFailure.message("url 不能为空") }
        let normalized = (raw.hasPrefix("http://") || raw.hasPrefix("https://")) ? raw : "https://" + raw
        guard let url = URL(string: normalized) else {
            throw ToolFailure.message("不是合法的 URL：\(raw)")
        }
        let limit = max(500, min(60000, intValue(args, "max_chars", fallback: 8000)))
        let data = try await fetchData(url: url)
        let html = decodeText(data)
        let text = stripHTML(html)
        if text.isEmpty {
            throw ToolFailure.message("网页里没有可读正文：\(url.absoluteString)")
        }
        if text.count <= limit { return text }
        return String(text.prefix(limit)) + "\n…（已截断，原文 \(text.count) 个字符）"
    }

    private static func fetchData(url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                         forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        var data = Data()
        var response: URLResponse?
        do {
            let result = try await URLSession.shared.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw ToolFailure.message("网络请求失败：\(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw ToolFailure.message("HTTP \(http.statusCode)：\(url.absoluteString)")
        }
        return data
    }

    private static func decodeText(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    private static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripHTML(_ html: String) -> String {
        var text = String(html.prefix(2_000_000))
        for tag in ["script", "style", "head", "noscript", "svg"] {
            text = text.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "<br[^>]*>", with: "\n",
                                         options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "</(p|div|li|tr|h[1-6]|section|article|blockquote|td|dd|dt)>", with: "\n",
                                         options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = decodeEntities(text)
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let collapsed = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            return collapsed.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    private static func decodeEntities(_ text: String) -> String {
        var value = text
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&apos;", "'"), ("&#39;", "'"), ("&mdash;", "—"), ("&ndash;", "–"),
            ("&hellip;", "…"), ("&middot;", "·"), ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&amp;", "&"),
        ]
        for (entity, replacement) in named {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return replaceNumericEntities(in: value)
    }

    private static func replaceNumericEntities(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]{1,6});",
                                                   options: [.caseInsensitive]) else { return text }
        let nsText = text as NSString
        var result = ""
        var cursor = 0
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            if match.range.location > cursor {
                result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let hexFlag = nsText.substring(with: match.range(at: 1))
            let digits = nsText.substring(with: match.range(at: 2))
            let radix = hexFlag.isEmpty ? 10 : 16
            if let code = UInt32(digits, radix: radix), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            } else {
                result += nsText.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsText.length {
            result += nsText.substring(from: cursor)
        }
        return result
    }

    // MARK: - 写代码文件

    private static func writeCodeFile(_ args: [String: Any]) throws -> String {
        let path = try string(args, "path")
        let language = ((try? string(args, "language", fallback: "")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let code = try string(args, "code")
        if code.isEmpty { throw ToolFailure.message("code 不能为空") }
        let suffix = extensionFor(language: language)
        let url = try writeData(Data(code.utf8), to: path, appendingExtension: suffix)
        let shown = Workspace.relativePath(of: url)
        let bytes = code.data(using: .utf8)?.count ?? 0
        if language.isEmpty {
            return "已写入 \(shown)（\(bytes) 字节）"
        }
        return "已写入 \(shown)（\(bytes) 字节，\(language)）"
    }

    private static func extensionFor(language: String) -> String {
        switch language.lowercased() {
        case "swift": return "swift"
        case "html", "htm": return "html"
        case "js", "javascript": return "js"
        case "py", "python": return "py"
        case "kt", "kotlin": return "kt"
        default: return ""
        }
    }

    // MARK: - 文件与转义

    /// 按工作目录解析路径，必要时补扩展名，写之前先把父目录建出来。
    private static func writeData(_ data: Data, to path: String, appendingExtension suffix: String) throws -> URL {
        var target = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty { throw ToolFailure.message("path 不能为空") }
        if (target as NSString).pathExtension.isEmpty && !suffix.isEmpty {
            target += "." + suffix
        }
        let url = try Workspace.resolve(target)
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            try data.write(to: url, options: .atomic)
        } catch {
            throw ToolFailure.message("写入失败：\(error.localizedDescription)")
        }
        return url
    }

    private static func utf8(_ text: String) -> Data {
        Data(text.utf8)
    }

    private static func xmlEscape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: out += "&amp;"
            case 0x3C: out += "&lt;"
            case 0x3E: out += "&gt;"
            case 0x22: out += "&quot;"
            case 0x27: out += "&apos;"
            default:
                if scalar.value < 0x20 && scalar.value != 0x09 && scalar.value != 0x0A && scalar.value != 0x0D {
                    continue
                }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: - 最小 ZIP writer（stored，不压缩）

    private struct ZipEntry {
        let name: String
        let data: Data
    }

    private static func makeZip(_ entries: [ZipEntry]) -> Data {
        var output = Data()
        var central = Data()
        let stamp = dosTimestamp()
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let checksum = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(output.count)

            appendUInt32(0x04034b50, into: &output)
            appendUInt16(20, into: &output)
            appendUInt16(0, into: &output)
            appendUInt16(0, into: &output)
            appendUInt16(stamp.0, into: &output)
            appendUInt16(stamp.1, into: &output)
            appendUInt32(checksum, into: &output)
            appendUInt32(size, into: &output)
            appendUInt32(size, into: &output)
            appendUInt16(UInt16(nameData.count), into: &output)
            appendUInt16(0, into: &output)
            output.append(nameData)
            output.append(entry.data)

            appendUInt32(0x02014b50, into: &central)
            appendUInt16(20, into: &central)
            appendUInt16(20, into: &central)
            appendUInt16(0, into: &central)
            appendUInt16(0, into: &central)
            appendUInt16(stamp.0, into: &central)
            appendUInt16(stamp.1, into: &central)
            appendUInt32(checksum, into: &central)
            appendUInt32(size, into: &central)
            appendUInt32(size, into: &central)
            appendUInt16(UInt16(nameData.count), into: &central)
            appendUInt16(0, into: &central)
            appendUInt16(0, into: &central)
            appendUInt16(0, into: &central)
            appendUInt16(0, into: &central)
            appendUInt32(0, into: &central)
            appendUInt32(offset, into: &central)
            central.append(nameData)
        }

        let centralOffset = UInt32(output.count)
        output.append(central)
        appendUInt32(0x06054b50, into: &output)
        appendUInt16(0, into: &output)
        appendUInt16(0, into: &output)
        appendUInt16(UInt16(entries.count), into: &output)
        appendUInt16(UInt16(entries.count), into: &output)
        appendUInt32(UInt32(central.count), into: &output)
        appendUInt32(centralOffset, into: &output)
        appendUInt16(0, into: &output)
        return output
    }

    private static func appendUInt16(_ value: UInt16, into data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32(_ value: UInt32, into data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func dosTimestamp() -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date()
        )
        let year = UInt16(max(1980, min(2107, parts.year ?? 2024)))
        let month = UInt16(max(1, min(12, parts.month ?? 1)))
        let day = UInt16(max(1, min(31, parts.day ?? 1)))
        let hour = UInt16(max(0, min(23, parts.hour ?? 0)))
        let minute = UInt16(max(0, min(59, parts.minute ?? 0)))
        let second = UInt16(max(0, min(29, (parts.second ?? 0) / 2)))
        let dosTime = (hour << 11) | (minute << 5) | second
        let dosDate = ((year - 1980) << 9) | (month << 5) | day
        return (dosTime, dosDate)
    }

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                if value & 1 == 1 {
                    value = 0xEDB88320 ^ (value >> 1)
                } else {
                    value = value >> 1
                }
            }
            table[index] = value
        }
        return table
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var checksum: UInt32 = 0xFFFFFFFF
        for byte in data {
            let index = Int((checksum ^ UInt32(byte)) & 0xFF)
            checksum = (checksum >> 8) ^ crcTable[index]
        }
        return checksum ^ 0xFFFFFFFF
    }
}
