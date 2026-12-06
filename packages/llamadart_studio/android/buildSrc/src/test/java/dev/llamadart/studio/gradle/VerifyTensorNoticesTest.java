package dev.llamadart.studio.gradle;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

import org.gradle.api.GradleException;
import org.gradle.testfixtures.ProjectBuilder;
import org.junit.BeforeClass;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

public class VerifyTensorNoticesTest {
    private static final String NOTICE_DIR = "assets/llamadart_notices/google_tensor/";
    private static final String LICENSE = "LICENSE";
    private static final String NOTICE = "THIRD_PARTY_NOTICE.txt";

    private static byte[] license;
    private static byte[] notice;

    @Rule public final TemporaryFolder temp = new TemporaryFolder();

    @BeforeClass
    public static void readPinnedNotices() throws IOException {
        File aar = new File(System.getProperty("studio.tensorRuntimeAar"));
        try (var zip = new ZipFile(aar)) {
            license = read(zip, LICENSE);
            notice = read(zip, NOTICE);
        }
    }

    private Map<String, byte[]> noticesUnder(String prefix) {
        var entries = new LinkedHashMap<String, byte[]>();
        entries.put(prefix + NOTICE_DIR + LICENSE, license);
        entries.put(prefix + NOTICE_DIR + NOTICE, notice);
        return entries;
    }

    @Test
    public void acceptsOrdinaryApkLayout() throws Exception {
        verify(archive("app-release.apk", noticesUnder("")));
    }

    @Test
    public void acceptsEveryApkInTheOutputDirectory() throws Exception {
        verify(archive("app-arm64-v8a-release.apk", noticesUnder("")),
            archive("app-armeabi-v7a-release.apk", noticesUnder("")));
    }

    @Test
    public void acceptsTensorFeatureAabLayout() throws Exception {
        var entries = noticesUnder("google_tensor_runtime/");
        entries.put("base/manifest/AndroidManifest.xml", new byte[] {1});
        verify(archive("app-release.aab", entries));
    }

    @Test
    public void rejectsEmptyArchiveSet() {
        var error = assertThrows(GradleException.class, this::verify);
        assertEquals("No Studio release archives to verify.", error.getMessage());
    }

    @Test
    public void rejectsApkMissingLicense() throws Exception {
        var entries = noticesUnder("");
        entries.remove(NOTICE_DIR + LICENSE);
        assertRejected(archive("app-release.apk", entries),
            "Missing " + NOTICE_DIR + LICENSE + " in app-release.apk.");
    }

    @Test
    public void rejectsApkMissingThirdPartyNotice() throws Exception {
        var entries = noticesUnder("");
        entries.remove(NOTICE_DIR + NOTICE);
        assertRejected(archive("app-release.apk", entries),
            "Missing " + NOTICE_DIR + NOTICE + " in app-release.apk.");
    }

    @Test
    public void rejectsAabMissingFeatureNotices() throws Exception {
        assertRejected(archive("app-release.aab", new LinkedHashMap<>()),
            "Missing google_tensor_runtime/" + NOTICE_DIR + LICENSE + " in app-release.aab.");
    }

    @Test
    public void rejectsSameSizeLicenseChange() throws Exception {
        var entries = noticesUnder("");
        entries.put(NOTICE_DIR + LICENSE, flipLastByte(license));
        assertRejected(archive("app-release.apk", entries),
            "Entry " + NOTICE_DIR + LICENSE + " in app-release.apk failed integrity verification.");
    }

    @Test
    public void rejectsSameSizeNoticeChange() throws Exception {
        var entries = noticesUnder("");
        entries.put(NOTICE_DIR + NOTICE, flipLastByte(notice));
        assertRejected(archive("app-release.apk", entries),
            "Entry " + NOTICE_DIR + NOTICE + " in app-release.apk failed integrity verification.");
    }

    @Test
    public void rejectsSameSizeNoticeChangeInAabFeature() throws Exception {
        var entries = noticesUnder("google_tensor_runtime/");
        entries.put("google_tensor_runtime/" + NOTICE_DIR + NOTICE, flipLastByte(notice));
        assertRejected(archive("app-release.aab", entries),
            "Entry google_tensor_runtime/" + NOTICE_DIR + NOTICE
                + " in app-release.aab failed integrity verification.");
    }

    @Test
    public void rejectsAabWithNoticesOnlyInBaseModule() throws Exception {
        assertRejected(archive("app-release.aab", noticesUnder("base/")),
            "Missing google_tensor_runtime/" + NOTICE_DIR + LICENSE + " in app-release.aab.");
    }

    @Test
    public void rejectsAabWithApkStyleRootNotices() throws Exception {
        assertRejected(archive("app-release.aab", noticesUnder("")),
            "Missing google_tensor_runtime/" + NOTICE_DIR + LICENSE + " in app-release.aab.");
    }

    @Test
    public void rejectsEveryArchiveWhenOneIsInvalid() throws Exception {
        var invalid = noticesUnder("");
        invalid.remove(NOTICE_DIR + NOTICE);
        assertRejected(
            "Missing " + NOTICE_DIR + NOTICE + " in app-armeabi-v7a-release.apk.",
            archive("app-arm64-v8a-release.apk", noticesUnder("")),
            archive("app-armeabi-v7a-release.apk", invalid));
    }

    private void assertRejected(File archive, String message) {
        assertRejected(message, archive);
    }

    private void assertRejected(String message, File... archives) {
        var error = assertThrows(GradleException.class, () -> verify(archives));
        assertEquals(message, error.getMessage());
    }

    private void verify(File... archives) throws Exception {
        var project = ProjectBuilder.builder().withProjectDir(temp.newFolder()).build();
        var task = project.getTasks().register("verifyTensorNotices", VerifyTensorNotices.class).get();
        task.getArchives().from((Object[]) archives);
        task.verifyNotices();
    }

    private File archive(String name, Map<String, byte[]> entries) throws IOException {
        File directory = temp.newFolder();
        File archive = new File(directory, name);
        try (var zip = new ZipOutputStream(Files.newOutputStream(archive.toPath()))) {
            for (var entry : entries.entrySet()) {
                zip.putNextEntry(new ZipEntry(entry.getKey()));
                zip.write(entry.getValue());
                zip.closeEntry();
            }
        }
        return archive;
    }

    private static byte[] flipLastByte(byte[] content) {
        byte[] changed = content.clone();
        changed[changed.length - 1] ^= 1;
        return changed;
    }

    private static byte[] read(ZipFile zip, String name) throws IOException {
        try (InputStream input = zip.getInputStream(zip.getEntry(name))) {
            return input.readAllBytes();
        }
    }
}
