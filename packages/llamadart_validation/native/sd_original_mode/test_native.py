"""Compile the real child on a recording C ABI; no SD runtime/model is used."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import run as operator

HEADER = r'''
#pragma once
#include <cstddef>
#include <cstdint>
struct sd_ctx_t;
struct sd_opt_t;
struct sd_tensor_t;
struct sd_result_t;
enum sd_status_t { SD_STATUS_OK=0, SD_STATUS_LOAD_FAILED=7, SD_STATUS_GENERATION_FAILED=8 };
enum { SD_TENSOR_U8=1 };
extern "C" {
sd_opt_t* sd_ctx_opt_create();
sd_opt_t* sd_img_gen_opt_create();
void sd_opt_free(sd_opt_t*);
sd_status_t sd_opt_set_string(sd_opt_t*,const char*,const char*);
sd_status_t sd_opt_set_int(sd_opt_t*,const char*,int64_t);
sd_status_t sd_opt_set_float(sd_opt_t*,const char*,double);
sd_status_t sd_opt_set_bool(sd_opt_t*,const char*,bool);
sd_tensor_t* sd_tensor_create(int32_t,size_t,const int64_t*,const void*,size_t);
void sd_tensor_free(sd_tensor_t*);
int64_t sd_tensor_dim(const sd_tensor_t*,size_t);
size_t sd_tensor_byte_size(const sd_tensor_t*);
const void* sd_tensor_data(const sd_tensor_t*);
size_t sd_result_get_image_count(const sd_result_t*);
const sd_tensor_t* sd_result_get_image(const sd_result_t*,size_t);
void sd_result_free(sd_result_t*);
sd_status_t sd_dart_ctx_create_v2(const sd_opt_t*,sd_ctx_t**);
const char* sd_get_model_version_name(sd_ctx_t*);
sd_status_t sd_dart_generate_image_v2(sd_ctx_t*,const sd_opt_t*,sd_result_t**);
void sd_dart_exit_free(sd_ctx_t*);
}
'''
STUB = r'''
#include "stable-diffusion.h"
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>
#include <variant>
#include <vector>
struct sd_ctx_t {};
struct sd_opt_t {
 std::map<std::string,std::variant<std::string,int64_t,double,bool>> values;
 template<class T> bool has(const char* key,T value) const {
  auto entry=values.find(key);
  return entry!=values.end() && std::holds_alternative<T>(entry->second)
      && std::get<T>(entry->second)==value;
 }
};
struct sd_tensor_t { std::vector<uint8_t> pixels; };
struct sd_result_t { sd_tensor_t image; };
extern "C" {
sd_opt_t* sd_ctx_opt_create(){return new sd_opt_t;}
sd_opt_t* sd_img_gen_opt_create(){return new sd_opt_t;}
void sd_opt_free(sd_opt_t*p){delete p;}
sd_status_t sd_opt_set_string(sd_opt_t*p,const char*k,const char*v){p->values[k]=std::string(v);return SD_STATUS_OK;}
sd_status_t sd_opt_set_int(sd_opt_t*p,const char*k,int64_t v){p->values[k]=v;return SD_STATUS_OK;}
sd_status_t sd_opt_set_float(sd_opt_t*p,const char*k,double v){p->values[k]=v;return SD_STATUS_OK;}
sd_status_t sd_opt_set_bool(sd_opt_t*p,const char*k,bool v){p->values[k]=v;return SD_STATUS_OK;}
sd_tensor_t* sd_tensor_create(int32_t,size_t,const int64_t*,const void*,size_t){return nullptr;}
void sd_tensor_free(sd_tensor_t*p){delete p;}
sd_status_t sd_dart_ctx_create_v2(const sd_opt_t*p,sd_ctx_t**out){
 const bool orig=p->values.count("taesd_path");
 const bool valid=p->has("backend",std::string("cpu")) && p->has("n_threads",int64_t(4))
     && p->has("eager_load",true) && p->has("batched_cfg",false)
     && p->has("conditioning_cache_size",int64_t(orig?4:0))
     && p->has("flash_attn_mode",std::string(orig?"off,diffusion=on":"off"))
     && p->has("conv_direct_mode",std::string("off"));
 if(!valid || std::getenv("FAIL_LOAD")
     || (orig && (!p->has("diffusion_flash_attn",true) || !p->has("vae_conv_direct",false)
         || !p->has("auto_fit",true)))) return SD_STATUS_LOAD_FAILED;
 *out=new sd_ctx_t;
 return SD_STATUS_OK;
}
const char* sd_get_model_version_name(sd_ctx_t*){return "SD 2.x";}
sd_status_t sd_dart_generate_image_v2(sd_ctx_t*,const sd_opt_t*p,sd_result_t**out){
 const bool valid=p->has("prompt",std::string("a red fox in a green forest, watercolor painting"))
     && p->has("width",int64_t(128)) && p->has("height",int64_t(128))
     && p->has("seed",int64_t(42)) && p->has("sample.steps",int64_t(1))
     && p->has("sample.guidance.txt_cfg",1.0) && p->has("sample.method",std::string("euler"))
     && p->has("sample.scheduler",std::string("discrete"));
 if(!valid || std::getenv("FAIL_GENERATE")) return SD_STATUS_GENERATION_FAILED;
 *out=new sd_result_t;
 auto& pixels=(*out)->image.pixels;
 pixels.resize(128*128*3);
 for(size_t i=0;i<pixels.size();++i) pixels[i]=std::getenv("TRIVIAL")?0:i%256;
 return SD_STATUS_OK;
}
size_t sd_result_get_image_count(const sd_result_t*){return 1;}
const sd_tensor_t* sd_result_get_image(const sd_result_t*p,size_t){return &p->image;}
int64_t sd_tensor_dim(const sd_tensor_t*,size_t axis){return axis==0?3:128;}
size_t sd_tensor_byte_size(const sd_tensor_t*p){return p->pixels.size();}
const void* sd_tensor_data(const sd_tensor_t*p){return p->pixels.data();}
void sd_result_free(sd_result_t*p){delete p;}
void sd_dart_exit_free(sd_ctx_t*p){delete p;std::fputs("FIXTURE_CONTEXT_FREED\n",stderr);}
}
'''


@unittest.skipIf(sys.platform == "win32", "POSIX dladdr fixture")
class NativeChildTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which("c++")
        if not compiler:
            if os.environ.get("CI"): raise AssertionError("C++ compiler required")
            raise unittest.SkipTest("C++ compiler unavailable")
        cls.temp = tempfile.TemporaryDirectory(prefix="sd24-native-model-free-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.root = Path(cls.temp.name)
        (cls.root / "stable-diffusion.h").write_text(HEADER)
        (cls.root / "sd_dart_wrapper.h").write_text('#include "stable-diffusion.h"\n')
        (cls.root / "stub.cpp").write_text(STUB)
        cls.source = operator.REPO / "example/basic_app/test/fixtures/image_container_native_reference.cpp"
        cls.compiler = compiler
        cls.binary = cls.build("child", cls.source)

    @classmethod
    def build(cls, name, source):
        binary = cls.root / name
        command = [cls.compiler, "-std=c++17", "-rdynamic", "-I" + str(cls.root), "-I" + str(cls.source.parent), str(source), str(cls.root / "stub.cpp"), "-o", str(binary)]
        if sys.platform != "darwin": command.append("-ldl")
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        if result.returncode: raise AssertionError(result.stderr[-8192:])
        return binary

    def invoke(self, name, original=True, env=None, binary=None):
        output = self.root / (name + ".ppm")
        argv = [str(binary or self.binary)] + (["--original-mode", "synthetic.pt", "synthetic-taesd.safetensors", str(output), str(binary or self.binary)] if original else ["synthetic.gguf", str(output)])
        result = subprocess.run(argv, capture_output=True, timeout=5, env={**os.environ, **(env or {})})
        return result, output

    def test_original_and_existing_modes_fill_distinct_real_call_parameters(self):
        for original in (False, True):
            result, output = self.invoke(str(original), original)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(output.read_bytes()), len(operator.PREFIX) + 49152)
            if original:
                rows = [json.loads(line[len(b"SD24_STAGE "):]) for line in result.stdout.splitlines() if line.startswith(b"SD24_STAGE ")]
                self.assertEqual([r["stage"] for r in rows], operator.STAGES)
                self.assertIn(b'"cache":4', result.stdout)

    def test_generation_failure_still_disposes_and_output_is_never_overwritten(self):
        result, output = self.invoke("failed", env={"FAIL_GENERATE": "1"})
        self.assertEqual(result.returncode, 4)
        self.assertFalse(output.exists())
        self.assertIn(b"FIXTURE_CONTEXT_FREED", result.stderr)
        result, output = self.invoke("existing")
        self.assertEqual(result.returncode, 0)
        before = output.read_bytes()
        result, _ = self.invoke("existing")
        self.assertEqual(result.returncode, 5)
        self.assertEqual(output.read_bytes(), before)

    def test_context_and_prompt_mutants_are_rejected_by_recording_abi(self):
        source = self.source.read_text()
        for i, (before, after) in enumerate([
                ('original_mode ? 4 : 0', '0'),
                ('"diffusion_flash_attn", true', '"diffusion_flash_attn", false'),
                ('watercolor painting', 'oil painting')]):
            changed = self.root / ("mutant" + str(i) + ".cpp")
            self.assertIn(before, source)
            changed.write_text(source.replace(before, after))
            binary = self.build("mutant" + str(i), changed)
            result, _ = self.invoke("mutant" + str(i), binary=binary)
            self.assertNotEqual(result.returncode, 0)

    @unittest.skipUnless(sys.platform in ("darwin", "linux"), "POSIX loader redirection")
    def test_redirected_dso_is_refused_before_context_and_guard_mutant_calls_it(self):
        root = self.root / "binding"
        root.mkdir()
        expected = root / "expected"
        redirected = root / "redirected"
        expected.mkdir()
        redirected.mkdir()
        library_name = "libstable-diffusion.dylib" if sys.platform == "darwin" else "libstable-diffusion.so"
        code = STUB.replace('const bool orig=p->values.count("taesd_path");',
            'if(const char* path=std::getenv("SD24_CONTEXT_MARKER")){if(FILE*f=std::fopen(path,"w")){std::fputs("CONTEXT_CALLED",f);std::fclose(f);}} const bool orig=p->values.count("taesd_path");')
        for directory in (expected, redirected):
            source = directory / "stub.cpp"
            source.write_text(code)
            library_flags = ["-dynamiclib", "-Wl,-install_name,@rpath/" + library_name] if sys.platform == "darwin" else ["-shared", "-fPIC", "-Wl,-soname," + library_name]
            command = [self.compiler, "-std=c++17", *library_flags, "-I" + str(self.root), str(source),
                       "-o", str(directory / library_name)]
            subprocess.run(command, check=True, capture_output=True, timeout=120)
        def linked(name, source):
            binary = root / name
            command = [self.compiler, "-std=c++17", "-I" + str(self.root),
                       "-I" + str(self.source.parent), str(source), "-L" + str(expected), "-lstable-diffusion", "-Wl,-rpath," + str(expected), "-o", str(binary)]
            if sys.platform != "darwin": command.append("-ldl")
            subprocess.run(command, check=True, capture_output=True, timeout=120)
            return binary
        binary = linked("guarded", self.source)
        marker = root / "context-called"
        clean = {k: v for k, v in os.environ.items() if k not in ("DYLD_LIBRARY_PATH", "DYLD_INSERT_LIBRARIES", "LD_LIBRARY_PATH", "LD_PRELOAD")}
        env = {**clean, "SD24_CONTEXT_MARKER": str(marker)}
        image = root / "expected.ppm"
        args = ["--original-mode", "synthetic-model", "synthetic-taesd", str(image), str(expected / library_name)]
        positive = subprocess.run([str(binary), *args], env=env, capture_output=True, timeout=5)
        self.assertEqual(positive.returncode, 0, positive.stderr)
        self.assertTrue(marker.exists())
        marker.unlink()
        image.unlink()
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(redirected)
        negative = subprocess.run([str(binary), *args], env=env, capture_output=True, timeout=5)
        self.assertEqual(negative.returncode, 8, negative.stderr)
        self.assertFalse(marker.exists(), "wrong runtime must not receive a context call")
        self.assertFalse(image.exists())
        self.assertIn(str(redirected).encode(), negative.stdout, "control must actually redirect the mapped DSO")
        mutant = root / "unguarded.cpp"
        source = self.source.read_text()
        self.assertIn('path_error || mapped != expected', source)
        mutant.write_text(source.replace('path_error || mapped != expected', 'path_error'))
        bypass = linked("unguarded", mutant)
        result = subprocess.run([str(bypass), *args], env=env, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(marker.exists(), "genuine guard-removal mutation must call the wrong runtime")
        self.assertTrue(image.exists())


if __name__ == "__main__": unittest.main()
