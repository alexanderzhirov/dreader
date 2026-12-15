# Inside the SDK image: the PocketBook SDK compiles the few C/ASM runtime
# sources, LDC compiles D, and GNU binutils create the archives.
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR armv7-a)
set(CMAKE_C_COMPILER pb740-sdk-cc)
set(CMAKE_ASM_COMPILER pb740-sdk-cc)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(CMAKE_C_COMPILER_WORKS TRUE)
set(CMAKE_ASM_COMPILER_WORKS TRUE)
