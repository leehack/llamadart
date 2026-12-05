package dev.llamadart.studio.gradle;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.zip.ZipFile;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.Project;
import org.gradle.api.file.ConfigurableFileCollection;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.provider.Property;
import org.gradle.api.tasks.Input;
import org.gradle.api.tasks.InputFiles;
import org.gradle.api.tasks.OutputDirectory;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;
import org.gradle.api.tasks.TaskProvider;

public abstract class StageNpuDispatch extends DefaultTask {
    private static final String LICENSE_SHA256 =
        "71c6915d04265772a0339bed47276942c678b45cc01534210ebe6984fd1aec65";

    public enum Kit {
        GOOGLE_TENSOR("google-tensor", "GoogleTensor", "google_tensor", 689114,
            "944aadafc6b362aa7fbb5467528d3d579c641e35cb056b5bbace854e816370a7",
            "c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b",
            "e1a57d3c031a43f9df1381bbb7806053f49b9ff7d770e69287160d77d387809e"),
        MEDIATEK("mediatek", "MediaTek", "mediatek", 232942,
            "9a9b1214b1cb5852a6f5cc9b019921eae3624af6715c289e01dc1fce12d674c3",
            "646334f5fba55f5bb61f3da5176cf2d48f1d69f316b228b4e63399c9d52a99d2",
            "edfcb51d9b2f67ec06542502e1ad0fceed3d106a274c4fc3105624e41a51a841");

        private final String artifact;
        private final String dispatchName;
        private final String noticeDir;
        private final long archiveSize;
        private final String archiveSha256;
        private final String dispatchSha256;
        private final String noticeSha256;

        Kit(String artifact, String dispatch, String noticeDir, long archiveSize,
            String archiveSha256, String dispatchSha256, String noticeSha256) {
            this.artifact = artifact;
            this.dispatchName = "libLiteRtDispatch_" + dispatch + ".so";
            this.noticeDir = noticeDir;
            this.archiveSize = archiveSize;
            this.archiveSha256 = archiveSha256;
            this.dispatchSha256 = dispatchSha256;
            this.noticeSha256 = noticeSha256;
        }

        public String getRelativeLibraryPath() {
            return "arm64-v8a/" + dispatchName;
        }

        private String noticePath() {
            return "llamadart_notices/" + noticeDir;
        }
    }

    @Input public abstract Property<Kit> getKit();
    @InputFiles @PathSensitive(PathSensitivity.NONE)
    public abstract ConfigurableFileCollection getArchive();
    @OutputDirectory public abstract DirectoryProperty getLibraries();
    @OutputDirectory public abstract DirectoryProperty getAssets();

    public static TaskProvider<StageNpuDispatch> register(Project project, Kit kit) {
        var archive = project.getConfigurations().detachedConfiguration(
            project.getDependencies().create("com.google.ai.edge.litert:litert-npu-runtime-"
                + kit.artifact + ":2.4.1@aar"));
        archive.setTransitive(false);
        var output = project.getLayout().getBuildDirectory().dir("generated/npuDispatch/" + kit.artifact);
        return project.getTasks().register("stageNpuDispatch" + kit.name(),
            StageNpuDispatch.class, task -> {
                task.getKit().set(kit);
                task.getArchive().from(archive);
                task.getLibraries().set(output.map(directory -> directory.dir("jniLibs")));
                task.getAssets().set(output.map(directory -> directory.dir("assets")));
            });
    }

    @TaskAction
    public void stage() throws IOException, NoSuchAlgorithmException {
        Kit kit = getKit().get();
        File aar = getArchive().getSingleFile();
        if (aar.length() != kit.archiveSize || !sha256(Files.readAllBytes(aar.toPath())).equals(kit.archiveSha256)) {
            throw new GradleException("LiteRT 2.4.1 " + kit.artifact + " AAR failed integrity verification.");
        }
        try (var zip = new ZipFile(aar)) {
            String library = kit.getRelativeLibraryPath();
            copyEntry(zip, "jni/" + library, getLibraries().file(library).get().getAsFile(), kit.dispatchSha256);
            var notices = getAssets().dir(kit.noticePath()).get();
            copyEntry(zip, "LICENSE", notices.file("LICENSE").getAsFile(), LICENSE_SHA256);
            copyEntry(zip, "THIRD_PARTY_NOTICE.txt",
                notices.file("THIRD_PARTY_NOTICE.txt").getAsFile(), kit.noticeSha256);
        }
    }

    static void verifyTensorNotices(ZipFile zip, String modulePrefix)
            throws IOException, NoSuchAlgorithmException {
        Kit kit = Kit.GOOGLE_TENSOR;
        String path = modulePrefix + "assets/" + kit.noticePath() + "/";
        readVerifiedEntry(zip, path + "LICENSE", LICENSE_SHA256);
        readVerifiedEntry(zip, path + "THIRD_PARTY_NOTICE.txt", kit.noticeSha256);
    }

    private static void copyEntry(ZipFile zip, String name, File destination, String digest)
            throws IOException, NoSuchAlgorithmException {
        byte[] content = readVerifiedEntry(zip, name, digest);
        Files.createDirectories(destination.toPath().getParent());
        Files.write(destination.toPath(), content);
    }

    private static byte[] readVerifiedEntry(ZipFile zip, String name, String digest)
            throws IOException, NoSuchAlgorithmException {
        var entry = zip.getEntry(name);
        String archive = new File(zip.getName()).getName();
        if (entry == null) throw new GradleException("Missing " + name + " in " + archive + ".");
        try (var input = zip.getInputStream(entry)) {
            byte[] content = input.readAllBytes();
            if (!sha256(content).equals(digest)) {
                throw new GradleException("Entry " + name + " in " + archive + " failed integrity verification.");
            }
            return content;
        }
    }

    private static String sha256(byte[] content) throws NoSuchAlgorithmException {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(content));
    }
}
