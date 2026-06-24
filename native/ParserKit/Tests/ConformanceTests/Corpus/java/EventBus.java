package com.acme.events;

import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Consumer;

/** A minimal type-keyed event bus. */
public final class EventBus {

    public record Subscription(String topic, long id) {}

    private final Map<String, List<Consumer<Object>>> handlers = new ConcurrentHashMap<>();

    public <T> void on(String topic, Consumer<T> handler) {
        @SuppressWarnings("unchecked")
        Consumer<Object> erased = (Consumer<Object>) handler;
        handlers.computeIfAbsent(topic, k -> new CopyOnWriteArrayList<>()).add(erased);
    }

    public void emit(String topic, Object payload) {
        var list = handlers.get(topic);
        if (list == null) {
            return;
        }
        for (var h : list) {
            h.accept(payload);
        }
    }

    public String describe(String topic) {
        int n = handlers.getOrDefault(topic, List.of()).size();
        // String holds braces and a paren that are not delimiters.
        return "topic '" + topic + "' has " + n + " handler(s) { active }";
    }

    enum Level {
        LOW, MEDIUM, HIGH;

        String tag() {
            return switch (this) {
                case LOW -> "[low]";
                case MEDIUM -> "[med]";
                case HIGH -> "[high]";
            };
        }
    }
}
