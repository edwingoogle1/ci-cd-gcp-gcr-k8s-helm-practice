package com.example.demo;

import java.util.Map;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class GreetingController {

    private final GreetingService greetingService;
    private final String appVersion;

    public GreetingController(GreetingService greetingService,
                              @Value("${app.version:dev}") String appVersion) {
        this.greetingService = greetingService;
        this.appVersion = appVersion;
    }

    @GetMapping("/")
    public Map<String, String> root() {
        return Map.of("app", "demo-app", "version", appVersion);
    }

    @GetMapping("/api/hello")
    public Map<String, String> hello(@RequestParam(name = "name", required = false) String name) {
        return Map.of("message", greetingService.greet(name));
    }
}
