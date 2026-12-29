pub const MAX_ENDPOINT_BYTES: usize = 2 * 1024;

#[derive(Clone, PartialEq, Eq)]
pub struct LocalEndpoint {
    pub(crate) host: String,
    pub(crate) port: u16,
    pub(crate) path: String,
    pub(crate) secure: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EndpointError {
    TooLong,
    InvalidScheme,
    InvalidAuthority,
    DnsNameNotAllowed,
    InvalidPort,
    EmptyPath,
}

impl LocalEndpoint {
    #[cfg(windows)]
    pub fn parse(value: &str) -> Result<Self, EndpointError> {
        Self::parse_endpoint(value, false)
    }

    pub(crate) fn parse_cloud(value: &str) -> Result<Self, EndpointError> {
        Self::parse_endpoint(value.trim_matches(' '), true)
    }

    fn parse_endpoint(value: &str, cloud: bool) -> Result<Self, EndpointError> {
        if value.len() > MAX_ENDPOINT_BYTES {
            return Err(EndpointError::TooLong);
        }
        if !value.bytes().all(|b| b.is_ascii_graphic()) || value.contains(['#', '\\']) {
            return Err(EndpointError::InvalidAuthority);
        }
        let (scheme, rest) = value
            .split_once("://")
            .ok_or(EndpointError::InvalidScheme)?;
        let secure = cloud && scheme.eq_ignore_ascii_case("https");
        if !secure && !(scheme == "http" || cloud && scheme.eq_ignore_ascii_case("http")) {
            return Err(EndpointError::InvalidScheme);
        }
        let (rest, query) = match rest.split_once('?') {
            Some((rest, query)) if cloud => {
                validate_query(query)?;
                (rest, format!("?{query}"))
            }
            Some(_) => return Err(EndpointError::InvalidAuthority),
            None => (rest, String::new()),
        };
        let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
        let path = if cloud {
            validate_component(path, false)?;
            let full = format!("/{path}");
            let base = full.trim_end_matches('/');
            if !base.is_empty()
                && base[1..].split('/').any(|segment| {
                    matches!(
                        segment.to_ascii_lowercase().replace("%2e", ".").as_str(),
                        "" | "." | ".."
                    )
                })
            {
                return Err(EndpointError::InvalidAuthority);
            }
            match base {
                "" => format!("/v1/chat/completions{query}"),
                _ if base.ends_with("/chat/completions") => format!("{base}{query}"),
                _ => format!("{base}/chat/completions{query}"),
            }
        } else if path.is_empty() || path.contains('@') {
            return Err(EndpointError::EmptyPath);
        } else {
            format!("/{path}")
        };
        let default_port = if secure { 443 } else { 80 };
        let (host, port_text) = if let Some(ipv6) = authority.strip_prefix('[') {
            let (host, suffix) = ipv6
                .split_once(']')
                .ok_or(EndpointError::InvalidAuthority)?;
            let ip = host
                .parse::<std::net::Ipv6Addr>()
                .map_err(|_| EndpointError::InvalidAuthority)?;
            if (cloud && ip.octets()[..10] == [0; 10] && !ip.is_loopback())
                || (!cloud && ip.to_ipv4_mapped().is_some())
            {
                return Err(EndpointError::InvalidAuthority);
            }
            let port = if suffix.is_empty() {
                None
            } else {
                Some(
                    suffix
                        .strip_prefix(':')
                        .ok_or(EndpointError::InvalidAuthority)?,
                )
            };
            (host, port)
        } else {
            match authority.split_once(':') {
                Some((host, port)) => (host, Some(port)),
                None => (authority, None),
            }
        };
        let port = match port_text {
            Some(port) if !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()) => port
                .parse::<u16>()
                .map_err(|_| EndpointError::InvalidPort)?,
            Some(_) => return Err(EndpointError::InvalidPort),
            None => default_port,
        };
        if port == 0 || host.is_empty() || host.len() > 253 {
            return Err(EndpointError::InvalidAuthority);
        }
        let host = host
            .parse::<std::net::IpAddr>()
            .map(|address| address.to_string())
            .unwrap_or_else(|_| host.to_ascii_lowercase());
        if !secure && !matches!(host.as_str(), "127.0.0.1" | "::1") {
            return Err(EndpointError::DnsNameNotAllowed);
        }
        if host == "localhost"
            || (host.parse::<std::net::Ipv4Addr>().is_err()
                && host.split('.').all(|label| {
                    label.bytes().all(|b| b.is_ascii_digit())
                        || label
                            .strip_prefix("0x")
                            .is_some_and(|n| n.bytes().all(|b| b.is_ascii_hexdigit()))
                }))
        {
            return Err(EndpointError::InvalidAuthority);
        }
        if secure
            && !host.contains(':')
            && !host.split('.').all(|label| {
                !label.is_empty()
                    && label.len() <= 63
                    && !label.starts_with('-')
                    && !label.ends_with('-')
                    && label
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-')
            })
        {
            return Err(EndpointError::InvalidAuthority);
        }
        let result = Self {
            host,
            port,
            path,
            secure,
        };
        if result.origin().len() + result.path.len() > MAX_ENDPOINT_BYTES {
            return Err(EndpointError::TooLong);
        }
        Ok(result)
    }

    pub(crate) fn origin(&self) -> String {
        let host = if self.host.contains(':') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        };
        let scheme = if self.secure { "https" } else { "http" };
        if self.port == if self.secure { 443 } else { 80 } {
            format!("{scheme}://{host}")
        } else {
            format!("{scheme}://{host}:{}", self.port)
        }
    }

    #[cfg(windows)]
    pub fn port(&self) -> u16 {
        self.port
    }
}

impl std::fmt::Debug for LocalEndpoint {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("LocalEndpoint")
            .field(&self.origin())
            .finish()
    }
}

fn validate_component(text: &str, query: bool) -> Result<(), EndpointError> {
    for (i, byte) in text.bytes().enumerate() {
        if !byte.is_ascii_alphanumeric()
            && !b"-._~!$&'()*+,;=:@/%".contains(&byte)
            && !(query && byte == b'?')
        {
            return Err(EndpointError::InvalidAuthority);
        }
        if byte == b'%'
            && !text
                .as_bytes()
                .get(i + 1..i + 3)
                .is_some_and(|pair| pair.iter().all(u8::is_ascii_hexdigit))
        {
            return Err(EndpointError::InvalidAuthority);
        }
    }
    Ok(())
}

fn validate_query(query: &str) -> Result<(), EndpointError> {
    validate_component(query, true)?;
    for field in query.split(['&', ';']) {
        let mut name = Vec::new();
        let mut rest = field.split('=').next().unwrap_or_default();
        while !rest.is_empty() {
            if rest.starts_with('%') {
                name.push(
                    u8::from_str_radix(&rest[1..3], 16)
                        .map_err(|_| EndpointError::InvalidAuthority)?,
                );
                rest = &rest[3..];
            } else {
                name.push(rest.as_bytes()[0]);
                rest = &rest[1..];
            }
        }
        let name = String::from_utf8(name).map_err(|_| EndpointError::InvalidAuthority)?;
        if matches!(
            name.to_ascii_lowercase().as_str(),
            "key"
                | "api_key"
                | "apikey"
                | "api-key"
                | "token"
                | "access_token"
                | "secret"
                | "password"
                | "signature"
                | "sig"
        ) {
            return Err(EndpointError::InvalidAuthority);
        }
    }
    Ok(())
}
