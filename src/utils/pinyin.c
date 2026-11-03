#include "pinyin.h"

#ifdef HAVE_ICU

#include <string.h>

#include <unicode/ustring.h>
#include <unicode/utrans.h>
#include <unicode/utypes.h>

static UTransliterator *transliterator = NULL;

static UTransliterator *
get_transliterator (void)
{
    UErrorCode status = U_ZERO_ERROR;
    UChar id[64];
    int32_t id_len = 0;

    if (transliterator != NULL)
        return transliterator;

    u_strFromUTF8 (id, 64, &id_len, "Han-Latin; Latin-ASCII", -1, &status);
    if (U_FAILURE (status))
        return NULL;

    transliterator = utrans_openU (id, id_len, UTRANS_FORWARD, NULL, 0, NULL, &status);
    if (U_FAILURE (status)) {
        transliterator = NULL;
        return NULL;
    }

    return transliterator;
}

static gboolean
contains_han (const char *text)
{
    const char *p = text;

    while (*p != '\0') {
        gunichar c = g_utf8_get_char (p);
        if ((c >= 0x3400 && c <= 0x4dbf)
                || (c >= 0x4e00 && c <= 0x9fff)
                || (c >= 0xf900 && c <= 0xfaff))
            return TRUE;
        p = g_utf8_next_char (p);
    }

    return FALSE;
}

char *
g4_pinyin_convert (const char *text)
{
    UTransliterator *trans;
    UErrorCode status = U_ZERO_ERROR;
    UChar *buf;
    char *out;
    GString *full, *initials;
    const char *p;
    gboolean prev_letter = FALSE;
    int32_t cap, out_len = 0, out_cap, utf8_len = 0;
    int attempt;

    if (text == NULL || *text == '\0' || !contains_han (text))
        return NULL;

    trans = get_transliterator ();
    if (trans == NULL)
        return NULL;

    cap = (int32_t) g_utf8_strlen (text, -1) * 8 + 64;
    buf = g_new (UChar, cap);

    /* Translate in place, growing once if the buffer turns out too small. */
    for (attempt = 0; attempt < 2; attempt++) {
        int32_t len = 0;
        int32_t limit;

        status = U_ZERO_ERROR;
        u_strFromUTF8 (buf, cap, &len, text, -1, &status);
        if (U_FAILURE (status))
            break;

        limit = len;
        out_len = len;
        utrans_transUChars (trans, buf, &out_len, cap, 0, &limit, &status);
        if (status == U_BUFFER_OVERFLOW_ERROR) {
            cap *= 2;
            buf = g_renew (UChar, buf, cap);
            continue;
        }
        break;
    }

    if (U_FAILURE (status)) {
        g_free (buf);
        return NULL;
    }

    out_cap = out_len * 4 + 8;
    out = g_malloc (out_cap);
    status = U_ZERO_ERROR;
    u_strToUTF8 (out, out_cap, &utf8_len, buf, out_len, &status);
    g_free (buf);
    if (U_FAILURE (status)) {
        g_free (out);
        return NULL;
    }

    full = g_string_new (NULL);
    initials = g_string_new (NULL);

    for (p = out; *p != '\0'; p = g_utf8_next_char (p)) {
        gunichar c = g_utf8_get_char (p);

        if (c < 0x80 && g_ascii_isalpha ((gchar) c)) {
            gchar lower = g_ascii_tolower ((gchar) c);
            g_string_append_c (full, lower);
            if (!prev_letter)
                g_string_append_c (initials, lower);
            prev_letter = TRUE;
        } else {
            prev_letter = FALSE;
        }
    }

    g_free (out);

    if (full->len == 0) {
        g_string_free (full, TRUE);
        g_string_free (initials, TRUE);
        return NULL;
    }

    out = g_strdup_printf ("%s\n%s", full->str, initials->str);
    g_string_free (full, TRUE);
    g_string_free (initials, TRUE);

    return out;
}

#else /* HAVE_ICU */

char *
g4_pinyin_convert (const char *text)
{
    (void) text;
    return NULL;
}

#endif /* HAVE_ICU */
