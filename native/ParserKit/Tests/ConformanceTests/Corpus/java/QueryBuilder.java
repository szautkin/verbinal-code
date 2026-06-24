package com.acme.db;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

/**
 * QueryBuilder — assembles SQL with bound parameters. Javadoc and text blocks
 * below hold apostrophes, quotes and unbalanced ) ] } that must not be flagged.
 */
public final class QueryBuilder {

    // A Java text block: } and ( inside are literal; \""" is an escaped triple quote.
    private static final String TEMPLATE = """
            SELECT id, name
            FROM users
            WHERE note = 'it''s fine' AND tag IN (?, ?, ?
            -- a trailing \""" sequence does not close this block
            """;

    private final List<String> columns = new ArrayList<>();
    private final List<Object> binds = new ArrayList<>();

    public QueryBuilder select(String... cols) {
        for (String c : cols) {
            columns.add(c);
        }
        return this;
    }

    public QueryBuilder bind(Object value) {
        binds.add(value);
        return this;
    }

    // Char literals containing delimiter characters and escapes.
    public static char openBrace() { return '{'; }
    public static char closeBrace() { return '}'; }
    public static char tick() { return '\''; }
    public static char slash() { return '\\'; }

    public String build(Map<String, Integer> limits) {
        // Nested generics — the angle brackets are not delimiters to balance.
        List<Map<String, List<Integer>>> plan = new ArrayList<>();
        String body = columns.isEmpty() ? "*" : String.join(", ", columns);
        var rendered = limits.entrySet().stream()
                .map(e -> e.getKey() + "<=" + e.getValue())
                .collect(Collectors.joining(" AND "));
        return switch (columns.size()) {
            case 0 -> "SELECT * /* empty } projection */ FROM t";
            default -> "SELECT " + body + " FROM t WHERE " + rendered + ";";
        };
    }
}
