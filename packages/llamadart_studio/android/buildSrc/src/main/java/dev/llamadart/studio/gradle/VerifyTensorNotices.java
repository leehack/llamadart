package dev.llamadart.studio.gradle;

import java.io.File;
import java.io.IOException;
import java.security.NoSuchAlgorithmException;
import java.util.zip.ZipFile;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.ConfigurableFileCollection;
import org.gradle.api.tasks.InputFiles;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;
import org.gradle.work.DisableCachingByDefault;

@DisableCachingByDefault(because = "Verification has no outputs")
public abstract class VerifyTensorNotices extends DefaultTask {
    @InputFiles @PathSensitive(PathSensitivity.NAME_ONLY)
    public abstract ConfigurableFileCollection getArchives();

    @TaskAction
    public void verifyNotices() throws IOException, NoSuchAlgorithmException {
        var archives = getArchives().getFiles();
        if (archives.isEmpty()) throw new GradleException("No Studio release archives to verify.");
        for (File archive : archives) {
            try (var zip = new ZipFile(archive)) {
                String prefix = archive.getName().endsWith(".aab") ? "google_tensor_runtime/" : "";
                StageNpuDispatch.verifyTensorNotices(zip, prefix);
            }
        }
    }
}
