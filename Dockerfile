# syntax=docker/dockerfile:1
# ---- Build stage ----
FROM maven:3.10.0-eclipse-temurin-27 AS build
WORKDIR /workspace
COPY pom.xml .
COPY config ./config
RUN mvn -B -q dependency:go-offline
COPY src ./src
# Tests, lint and SAST already ran in CI; here we only package.
RUN mvn -B -q package -DskipTests -Dcheckstyle.skip -Djacoco.skip

# ---- Runtime stage: distroless, non-root, no shell (Java 21 JVM runs the Java 17 bytecode) ----
FROM gcr.io/distroless/java21-debian13:nonroot
WORKDIR /app
COPY --from=build /workspace/target/app.jar /app/app.jar
ENV JAVA_TOOL_OPTIONS="-XX:MaxRAMPercentage=70 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512k"
EXPOSE 8080
USER 65532:65532
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
