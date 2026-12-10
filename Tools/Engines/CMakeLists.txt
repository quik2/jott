# Builds the two engines Jott links, whisper.cpp (speech) and llama.cpp
# (Polish), against ONE copy of ggml: llama.cpp's. Both projects skip their
# own ggml when a `ggml` target already exists, so ggml is added first.
# The Makefile configures this with -DJOT_LLAMA_DIR and -DJOT_WHISPER_DIR
# (`make engines`); `make verify-engines` checks that the result holds a
# single ggml.
cmake_minimum_required(VERSION 3.14)
project(jot_engines C CXX)

add_subdirectory(${JOT_LLAMA_DIR}/ggml ggml)
add_subdirectory(${JOT_WHISPER_DIR} whisper)
add_subdirectory(${JOT_LLAMA_DIR} llama)
