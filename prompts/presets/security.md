# Focus preset: security

Weigh security above the other checks: injection (SQL, shell, path, template), authentication and authorization
(every route or action checks who the caller is and what they may touch; tenant and ownership isolation), secrets
in code, logs or responses, unsafe input handling and deserialization, SSRF and outbound requests to user-supplied
addresses, crypto misuse, sensitive data exposure (logs, errors, caches, analytics), and risky new dependencies.
A security finding is blocking when an attacker or an ordinary user can actually reach it.
