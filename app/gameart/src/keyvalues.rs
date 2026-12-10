//! Valve's KeyValues text, the format of Steam's `libraryfolders.vdf` and `appmanifest_<id>.acf`:
//! `"key" "value"` pairs and `"key" { ... }` blocks, with `//` comments.

use crate::{Error, Result};

/// Blocks inside blocks: Steam's files go three deep.
const DEEPEST: usize = 32;

#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Value {
    Text(String),
    Block(Vec<(String, Value)>),
}

impl Value {
    /// The value of the first key that matches, ignoring case as Steam does.
    pub(crate) fn get(&self, key: &str) -> Option<&Value> {
        match self {
            Value::Block(pairs) => pairs.iter().find(|(name, _)| name.eq_ignore_ascii_case(key)).map(|(_, value)| value),
            Value::Text(_) => None,
        }
    }

    pub(crate) fn text(&self) -> Option<&str> {
        match self {
            Value::Text(text) => Some(text),
            Value::Block(_) => None,
        }
    }

    pub(crate) fn pairs(&self) -> &[(String, Value)] {
        match self {
            Value::Block(pairs) => pairs,
            Value::Text(_) => &[],
        }
    }
}

#[derive(Debug, PartialEq)]
enum Token {
    Open,
    Close,
    Text(String),
}

fn tokens(text: &str) -> Result<Vec<Token>> {
    let mut tokens = Vec::new();
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '{' => tokens.push(Token::Open),
            '}' => tokens.push(Token::Close),
            '/' if chars.peek() == Some(&'/') => {
                for c in chars.by_ref() {
                    if c == '\n' {
                        break;
                    }
                }
            }
            '"' => {
                let mut word = String::new();
                loop {
                    match chars.next() {
                        None => return Err(Error::new("a quoted text never ends")),
                        Some('"') => break,
                        Some('\\') => match chars.next() {
                            Some('n') => word.push('\n'),
                            Some('t') => word.push('\t'),
                            Some(other) => word.push(other),
                            None => return Err(Error::new("a quoted text never ends")),
                        },
                        Some(other) => word.push(other),
                    }
                }
                tokens.push(Token::Text(word));
            }
            c if c.is_whitespace() => {}
            c => {
                // A word without quotes, as old files have
                let mut word = c.to_string();
                while let Some(&next) = chars.peek() {
                    if next.is_whitespace() || matches!(next, '{' | '}' | '"') {
                        break;
                    }
                    word.push(next);
                    chars.next();
                }
                tokens.push(Token::Text(word));
            }
        }
    }
    Ok(tokens)
}

/// Pairs until the end of a block (`inside`) or of the text.
fn pairs(tokens: &mut std::iter::Peekable<std::vec::IntoIter<Token>>, depth: usize, inside: bool) -> Result<Vec<(String, Value)>> {
    if depth > DEEPEST {
        return Err(Error::new("blocks nested too deep"));
    }
    let mut pairs = Vec::new();
    loop {
        let key = match tokens.next() {
            None if inside => return Err(Error::new("a block never ends")),
            None => return Ok(pairs),
            Some(Token::Close) if inside => return Ok(pairs),
            Some(Token::Text(key)) => key,
            Some(_) => return Err(Error::new("a brace where a key should be")),
        };
        let value = match tokens.next() {
            Some(Token::Text(value)) => Value::Text(value),
            Some(Token::Open) => Value::Block(self::pairs(tokens, depth + 1, true)?),
            _ => return Err(Error::new(format!("'{key}' has no value"))),
        };
        // A condition such as [$WIN32] after a value
        if let Some(Token::Text(next)) = tokens.peek() {
            if next.starts_with('[') && next.ends_with(']') {
                tokens.next();
            }
        }
        pairs.push((key, value));
    }
}

/// The whole text as one block.
pub(crate) fn parse(text: &str) -> Result<Value> {
    let mut tokens = tokens(text)?.into_iter().peekable();
    Ok(Value::Block(pairs(&mut tokens, 0, false)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_steam_files() {
        let text = "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"C:\\\\Program Files (x86)\\\\Steam\"\n\t\t\"apps\"\n\t\t{\n\t\t\t\"2694490\"\t\t\"154619927926\"\n\t\t}\n\t}\n\t// a comment\n\t\"1\" { \"path\" \"D:\\\\Games\\\\Steam\" }\n}\n";
        let root = parse(text).unwrap();
        let folders = root.get("LibraryFolders").unwrap();
        assert_eq!(folders.pairs().len(), 2);
        assert_eq!(folders.get("0").unwrap().get("path").unwrap().text(), Some("C:\\Program Files (x86)\\Steam"));
        assert_eq!(folders.get("1").unwrap().get("PATH").unwrap().text(), Some("D:\\Games\\Steam"));
        assert!(folders.get("0").unwrap().get("apps").unwrap().get("2694490").is_some());

        let manifest = parse("\"AppState\"\n{\n\t\"appid\"\t\t\"2694490\"\n\t\"installdir\"\t\t\"Path of Exile 2\"\n\t\"name\" \"Path of \\\"Exile\\\" 2\" [$WIN32]\n}").unwrap();
        let state = manifest.get("appstate").unwrap();
        assert_eq!(state.get("installdir").unwrap().text(), Some("Path of Exile 2"));
        assert_eq!(state.get("name").unwrap().text(), Some("Path of \"Exile\" 2"));
        // Old files: words without quotes
        assert_eq!(parse("LibraryFolders { 1 D:\\Steam }").unwrap().get("libraryfolders").unwrap().get("1").unwrap().text(), Some("D:\\Steam"));
    }

    #[test]
    fn damaged_files_are_errors() {
        for text in ["\"a\" {", "\"a\" \"b", "\"a\"", "}", "{ }", "\"a\" { \"b\" }", "\"a\" \"b\\"] {
            assert!(parse(text).is_err(), "{text:?}");
        }
        let deep = format!("{}{}", "\"a\" { ".repeat(100), "} ".repeat(100));
        assert!(parse(&deep).is_err());
        assert_eq!(parse("").unwrap(), Value::Block(Vec::new()));
    }
}
