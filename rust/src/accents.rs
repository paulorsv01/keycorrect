use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

const INDEX: &str = include_str!("../data/pt-br-accents.tsv");
const FREQUENCIES: &str = include_str!("../data/pt-frequency.tsv");
const CONTEXT: &str = include_str!("../data/pt-context.tsv");

pub enum AccentMatch {
    Missing,
    Keep,
    Replace(String),
}

pub fn lookup(word: &str) -> AccentMatch {
    let lower = word.to_lowercase();
    let key: String = lower.nfd().filter(|&c| !is_combining_mark(c)).collect();
    if !(2..=40).contains(&key.len()) || !key.bytes().all(|c| c.is_ascii_lowercase()) {
        return AccentMatch::Missing;
    }
    let Some(candidate) = find(INDEX, &key) else {
        return AccentMatch::Missing;
    };
    if candidate.is_empty() || lower == candidate {
        return AccentMatch::Keep;
    }
    // Keep any accent the user already chose. The index adds missing marks only.
    if !lower
        .chars()
        .zip(candidate.chars())
        .all(|(typed, restored)| typed.is_ascii() || typed == restored)
    {
        return AccentMatch::Keep;
    }
    let restored = word
        .chars()
        .zip(candidate.chars())
        .map(|(typed, restored)| {
            if typed.is_uppercase() {
                restored.to_uppercase().next().unwrap_or(restored)
            } else {
                restored
            }
        })
        .collect();
    AccentMatch::Replace(restored)
}

pub fn zipf(word: &str) -> u16 {
    find(FREQUENCIES, word)
        .and_then(|value| value.parse().ok())
        .unwrap_or(0)
}

pub fn context_count(key: &str) -> u32 {
    find(CONTEXT, key)
        .and_then(|value| value.parse().ok())
        .unwrap_or(0)
}

fn find(table: &'static str, key: &str) -> Option<&'static str> {
    let bytes = table.as_bytes();
    let mut start = table.find('\n')? + 1;
    let mut end = table.len();
    // Both bounds are row boundaries. Find the row containing the midpoint.
    while start < end {
        let mid = start + (end - start) / 2;
        let row_start = bytes[start..mid]
            .iter()
            .rposition(|&byte| byte == b'\n')
            .map_or(start, |offset| start + offset + 1);
        let row_end = mid + bytes[mid..end].iter().position(|&byte| byte == b'\n')?;
        let (row_key, candidate) = table[row_start..row_end].split_once('\t')?;
        match row_key.cmp(key) {
            std::cmp::Ordering::Less => start = row_end + 1,
            std::cmp::Ordering::Greater => end = row_start,
            std::cmp::Ordering::Equal => return Some(candidate),
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn restores_unique_forms_and_respects_case_and_existing_marks() {
        for (typed, expected) in [
            ("nao", "não"),
            ("NAO", "NÃO"),
            ("Voce", "Você"),
            ("coracao", "coração"),
            ("informaçoes", "informações"),
            ("abencoavamos", "abençoávamos"),
            ("excecao", "exceção"),
            ("parabens", "parabéns"),
            ("onibus", "ônibus"),
            ("portugues", "português"),
        ] {
            assert!(
                matches!(lookup(typed), AccentMatch::Replace(result) if result == expected),
                "{typed}"
            );
        }
        for word in ["não", "esta", "pais", "sabia", "musica", "bencao", "náo"] {
            assert!(matches!(lookup(word), AccentMatch::Keep), "{word}");
        }
        assert!(matches!(lookup("zzzzzz"), AccentMatch::Missing));
    }

    #[test]
    fn index_is_sorted_and_searches_both_ends() {
        let mut rows = INDEX.lines().skip(1);
        let first = rows.next().unwrap().split_once('\t').unwrap().0;
        let mut previous = first;
        for row in rows {
            let (key, _) = row.split_once('\t').unwrap();
            assert!(previous < key);
            previous = key;
        }
        assert!(find(INDEX, first).is_some());
        assert!(find(INDEX, previous).is_some());
    }
}
