package dev.llamadart.studio.gradle;

import groovy.json.JsonSlurper;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Pattern;
import javax.inject.Inject;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.file.FileSystemOperations;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.tasks.InputDirectory;
import org.gradle.api.tasks.InputFile;
import org.gradle.api.tasks.Optional;
import org.gradle.api.tasks.OutputDirectory;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;

public abstract class StageHexagonAssets extends DefaultTask {
    private static final String MANIFEST = "hexagon-assets.json";
    private static final String NOTICES = "HEXAGON-NOTICES.txt";
    private static final Pattern SKELETON = Pattern.compile("assets/hexagon/libggml-htp-v[0-9]+\\.so");
    private static final Pattern RELEASE_TAG = Pattern.compile(
        "^const llamaCppTag = '([A-Za-z0-9.-]+)';$", Pattern.MULTILINE);

    @InputFile @PathSensitive(PathSensitivity.NONE)
    public abstract RegularFileProperty getReleasePins();

    @Optional @InputDirectory @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getSidecar();

    @OutputDirectory public abstract DirectoryProperty getAssets();

    @Inject protected abstract FileSystemOperations getFiles();

    public static String releaseTag(String pins) {
        var match = RELEASE_TAG.matcher(pins);
        if (!match.find()) {
            throw new GradleException("Cannot resolve llamaCppTag from native_release_pins.dart.");
        }
        return match.group(1);
    }

    @TaskAction
    public void stage() throws IOException, NoSuchAlgorithmException {
        var output = getAssets().get().getAsFile();
        getFiles().delete(spec -> spec.delete(output));
        Files.createDirectories(output.toPath());
        if (!getSidecar().isPresent()) {
            return;
        }
        Path source = getSidecar().get().getAsFile().toPath();
        byte[] manifest = readFile(source, MANIFEST);
        Object parsed = new JsonSlurper().parse(manifest);
        if (!(parsed instanceof Map<?, ?> document) || !(document.get("files") instanceof Map<?, ?> files)) {
            throw new GradleException("Hexagon asset manifest has no file digests.");
        }
        var staged = new LinkedHashMap<String, byte[]>();
        for (var entry : files.entrySet()) {
            if (entry.getKey() instanceof String name && (name.equals(NOTICES) || SKELETON.matcher(name).matches())) {
                byte[] bytes = readFile(source, name);
                String digest = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
                if (!digest.equals(entry.getValue())) {
                    throw new GradleException("SHA-256 mismatch for Hexagon sidecar file " + name + ".");
                }
                staged.put(Path.of(name).getFileName().toString(), bytes);
            }
        }
        if (!staged.containsKey(NOTICES) || staged.size() < 2) {
            throw new GradleException("Hexagon manifest must list the notices and DSP skeletons.");
        }
        staged.put(MANIFEST, manifest);
        Path assets = Files.createDirectory(output.toPath().resolve("hexagon"));
        for (var entry : staged.entrySet()) {
            Files.write(assets.resolve(entry.getKey()), entry.getValue());
        }
        getLogger().lifecycle("Staged {} Hexagon DSP assets.", staged.size());
    }

    private static byte[] readFile(Path source, String name) throws IOException {
        Path file = source.resolve(name);
        if (!Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)) {
            throw new GradleException("Missing regular Hexagon sidecar file " + name + ".");
        }
        return Files.readAllBytes(file);
    }
}
