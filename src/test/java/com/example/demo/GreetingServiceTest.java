package com.example.demo;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.NullAndEmptySource;
import org.junit.jupiter.params.provider.ValueSource;

class GreetingServiceTest {

    private final GreetingService service = new GreetingService();

    @Test
    void greetsByName() {
        assertThat(service.greet("Alice")).isEqualTo("Hello from k3s, Alice!");
    }

    @ParameterizedTest
    @NullAndEmptySource
    @ValueSource(strings = {"   ", "<>!@#"})
    void fallsBackToDefaultName(String input) {
        assertThat(service.greet(input)).isEqualTo("Hello from k3s, World!");
    }

    @Test
    void stripsUnsafeCharacters() {
        assertThat(service.greet("<script>Bob</script>")).isEqualTo("Hello from k3s, scriptBobscript!");
    }

    @Test
    void truncatesLongNames() {
        String longName = "a".repeat(GreetingService.MAX_NAME_LENGTH + 10);
        assertThat(service.sanitize(longName)).hasSize(GreetingService.MAX_NAME_LENGTH);
    }
}
