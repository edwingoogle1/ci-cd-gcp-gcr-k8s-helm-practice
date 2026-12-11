package com.example.demo;

import org.springframework.stereotype.Service;

/** Business logic kept separate from the web layer so it can be unit tested. */
@Service
public class GreetingService {

    static final int MAX_NAME_LENGTH = 50;
    private static final String DEFAULT_NAME = "World";

    /**
     * Builds a greeting. Input is trimmed, length-limited and restricted to
     * letters, digits, spaces and hyphens to avoid reflecting arbitrary content.
     */
    public String greet(String name) {
        String safeName = sanitize(name);
        return "Hello from k3s, " + safeName + "!";
    }

    String sanitize(String name) {
        if (name == null || name.isBlank()) {
            return DEFAULT_NAME;
        }
        String cleaned = name.trim().replaceAll("[^\\p{L}\\p{N} \\-]", "");
        if (cleaned.isEmpty()) {
            return DEFAULT_NAME;
        }
        return cleaned.length() > MAX_NAME_LENGTH ? cleaned.substring(0, MAX_NAME_LENGTH) : cleaned;
    }
}
