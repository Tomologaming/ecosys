use std::env;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Lang {
    De,
    En,
}

impl Lang {
    /// Explicit `--lang` value, else `ECOSYS_LANG`, else the system locale.
    pub fn resolve(explicit: Option<&str>) -> Result<Self, String> {
        if let Some(value) = explicit {
            return Self::parse(value)
                .ok_or_else(|| format!("Unsupported language '{value}'. Use 'de' or 'en'."));
        }
        for key in ["ECOSYS_LANG", "LC_ALL", "LC_MESSAGES", "LANG"] {
            if let Ok(value) = env::var(key) {
                let lower = value.to_ascii_lowercase();
                if lower.starts_with("de") {
                    return Ok(Self::De);
                }
                if lower.starts_with("en") {
                    return Ok(Self::En);
                }
            }
        }
        Ok(Self::En)
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value.to_ascii_lowercase().as_str() {
            "de" | "de-de" | "german" | "deutsch" => Some(Self::De),
            "en" | "en-us" | "en-gb" | "english" => Some(Self::En),
            _ => None,
        }
    }

    pub fn is_de(self) -> bool {
        self == Self::De
    }

    /// Pick the German text for `Lang::De`, otherwise the English text.
    pub fn t<'a>(self, de: &'a str, en: &'a str) -> &'a str {
        if self.is_de() { de } else { en }
    }
}
