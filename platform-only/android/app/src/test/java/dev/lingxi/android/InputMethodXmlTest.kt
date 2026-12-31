package dev.lingxi.android

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class InputMethodXmlTest {
    @Test fun versionedXmlOnlyAddsTheInlineDeclaration() {
        val base = parse(resource("xml/input_method.xml"))
        val versioned = parse(resource("xml-v30/input_method.xml"))

        val baseAttributes = attributes(base.documentElement)
        val versionedAttributes = attributes(versioned.documentElement)
        // 除内联声明外，两套 XML 的根元素属性完全一致。
        assertEquals(baseAttributes, versionedAttributes.filterKeys { it != "android:supportsInlineSuggestions" })
        assertFalse(baseAttributes.containsKey("android:supportsInlineSuggestions"))
        assertEquals("true", versionedAttributes["android:supportsInlineSuggestions"])
    }

    @Test fun subtypesStayIdentical() {
        val base = parse(resource("xml/input_method.xml"))
        val versioned = parse(resource("xml-v30/input_method.xml"))
        val baseSubtype = base.getElementsByTagName("subtype").item(0) as Element
        val versionedSubtype = versioned.getElementsByTagName("subtype").item(0) as Element
        assertEquals(attributes(baseSubtype), attributes(versionedSubtype))
        assertTrue(baseSubtype.hasAttribute("android:imeSubtypeLocale"))
    }

    private fun attributes(element: Element): Map<String, String> {
        val map = linkedMapOf<String, String>()
        val nodes = element.attributes
        for (index in 0 until nodes.length) {
            val node = nodes.item(index)
            map[node.nodeName] = node.nodeValue
        }
        return map
    }

    private fun parse(file: File) =
        DocumentBuilderFactory.newInstance().apply { isNamespaceAware = false }.newDocumentBuilder().parse(file)

    /** 单元测试的工作目录是模块目录，找不到时向上找模块根目录。 */
    private fun resource(relative: String): File {
        var directory = File("").absoluteFile
        repeat(8) {
            for (prefix in listOf("src/main/res/", "app/src/main/res/")) {
                val candidate = File(directory, "$prefix$relative")
                if (candidate.isFile) return candidate
            }
            directory = directory.parentFile ?: return missing(relative)
        }
        return missing(relative)
    }

    private fun missing(relative: String): Nothing =
        throw AssertionError("找不到资源 $relative，工作目录 ${File("").absolutePath}")
}
