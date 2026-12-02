// Small text helpers the rules share. They spell out what "a space", "a letter or digit" and "a
// character" mean, because the regular expressions of the JVM and of Android disagree about \s and \d.
package herdrvoice.core

import java.text.BreakIterator

/** White space as the other clients see it: Unicode spaces and separators, the ASCII controls, and NEL. */
internal fun isSpace(c: Char): Boolean = c.isWhitespace() || Character.isSpaceChar(c) || c == '\u0085' || c == '﻿'

/** The same as a piece of a regular expression, for both the JVM and Android. */
internal const val SP = "[\\s\\p{Z}\\u0085\\uFEFF]"
internal const val NOT_SP = "[^\\s\\p{Z}\\u0085\\uFEFF]"

internal fun isAlnum(codePoint: Int): Boolean = when (Character.getType(codePoint).toByte()) {
    Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER, Character.MODIFIER_LETTER,
    Character.OTHER_LETTER, Character.NON_SPACING_MARK, Character.ENCLOSING_MARK, Character.COMBINING_SPACING_MARK,
    Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
    else -> false
}

internal fun codePoints(s: String): List<Int> {
    val out = ArrayList<Int>(s.length)
    var i = 0
    while (i < s.length) {
        val cp = s.codePointAt(i)
        out.add(cp)
        i += Character.charCount(cp)
    }
    return out
}

internal fun fromCodePoint(cp: Int): String = String(Character.toChars(cp))

/** The pieces between runs of white space; never an empty piece. */
internal fun splitSpaces(s: String): List<String> {
    val out = ArrayList<String>()
    var start = -1
    for (i in s.indices) {
        if (isSpace(s[i])) {
            if (start >= 0) { out.add(s.substring(start, i)); start = -1 }
        } else if (start < 0) start = i
    }
    if (start >= 0) out.add(s.substring(start))
    return out
}

internal fun trimSpaces(s: String): String = s.trim { isSpace(it) }

/** The pieces between single spaces (U+0020 only), empty ones left out. */
internal fun words(s: String): List<String> = s.split(' ').filter { it.isNotEmpty() }

/** Characters as a person counts them: a letter with its accents, or an emoji, is one. */
internal fun graphemes(s: String): List<String> {
    val it = BreakIterator.getCharacterInstance()
    it.setText(s)
    val out = ArrayList<String>()
    var start = it.first()
    var end = it.next()
    while (end != BreakIterator.DONE) {
        out.add(s.substring(start, end))
        start = end
        end = it.next()
    }
    return out
}

/** Lower case, everything but letters and digits turned into spaces, runs of spaces collapsed. */
fun squash(text: String): String {
    val sb = StringBuilder()
    for (cp in codePoints(text.lowercase())) if (isAlnum(cp)) sb.appendCodePoint(cp) else sb.append(' ')
    return words(sb.toString()).joinToString(" ")
}
