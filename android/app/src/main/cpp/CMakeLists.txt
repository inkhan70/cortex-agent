cmake_minimum_required(VERSION 3.18)
project(cortex_llama_bridge CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Prebuilt llama.cpp / ggml shared libraries (arm64-v8a, NDK 26, android-24).
# They live in jniLibs so Gradle packages them, and are linked here so the
# bridge resolves llama_* at load time rather than by manual dlopen.
set(PREBUILT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}")
set(LLAMA_INCLUDE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/llama.cpp/include")
set(GGML_INCLUDE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/llama.cpp/ggml/include")

add_library(llama SHARED IMPORTED)
set_target_properties(llama PROPERTIES IMPORTED_LOCATION "${PREBUILT_DIR}/libllama.so")

add_library(ggml SHARED IMPORTED)
set_target_properties(ggml PROPERTIES IMPORTED_LOCATION "${PREBUILT_DIR}/libggml.so")

add_library(ggml-base SHARED IMPORTED)
set_target_properties(ggml-base PROPERTIES IMPORTED_LOCATION "${PREBUILT_DIR}/libggml-base.so")

add_library(ggml-cpu SHARED IMPORTED)
set_target_properties(ggml-cpu PROPERTIES IMPORTED_LOCATION "${PREBUILT_DIR}/libggml-cpu.so")

add_library(cortex_llama SHARED cortex_llama.cpp)

target_include_directories(cortex_llama PRIVATE
        "${LLAMA_INCLUDE_DIR}"
        "${GGML_INCLUDE_DIR}")

find_library(log-lib log)
find_library(android-lib android)

# Link the small bridge against the NDK's static C++ runtime. This avoids a
# common production APK failure where libc++_shared.so is omitted from a manual
# jniLibs bundle and DynamicLibrary.open() then fails with a missing dependency.
# The bundled llama.cpp/ggml shared objects do not require libc++_shared.
target_link_options(cortex_llama PRIVATE -static-libstdc++)

target_link_libraries(cortex_llama
        llama
        ggml
        ggml-base
        ggml-cpu
        ${log-lib}
        ${android-lib})
