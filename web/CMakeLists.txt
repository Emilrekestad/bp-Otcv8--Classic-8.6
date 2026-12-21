# The browser build of the client. See README.md; run build.sh, which finds the
# third-party sources and calls this through emcmake.
cmake_minimum_required(VERSION 3.16)
project(backpackot_web C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

foreach(dir LUA_SOURCE PHYSFS_SOURCE ZLIB_SOURCE BOOST_INCLUDE)
    if(NOT ${dir})
        message(FATAL_ERROR "Set -D${dir}=<path>")
    endif()
endforeach()

set(SRC ${CMAKE_CURRENT_SOURCE_DIR}/../src)

# WebAssembly exceptions and longjmp: about twice as fast as the JavaScript
# ones. Needs Chrome 95, Firefox 100 or Safari 15.2.
add_compile_options(-fwasm-exceptions -sSUPPORT_LONGJMP=wasm)

file(GLOB ZLIB_FILES ${ZLIB_SOURCE}/*.c)
list(FILTER ZLIB_FILES EXCLUDE REGEX "gz[a-z]*\\.c$")
file(GLOB LUA_FILES ${LUA_SOURCE}/l*.c)
list(FILTER LUA_FILES EXCLUDE REGEX "/(lua|luac)\\.c$")
file(GLOB PHYSFS_FILES ${PHYSFS_SOURCE}/src/*.c)
add_library(thirdparty STATIC ${ZLIB_FILES} ${LUA_FILES} ${PHYSFS_FILES})
target_include_directories(thirdparty PUBLIC ${ZLIB_SOURCE} ${LUA_SOURCE} ${PHYSFS_SOURCE}/src ${CMAKE_CURRENT_SOURCE_DIR}/compat)
target_compile_definitions(thirdparty PRIVATE PHYSFS_SUPPORTS_DEFAULT=0 PHYSFS_SUPPORTS_ZIP=1 PHYSFS_PLATFORM_LINUX=0 PHYSFS_PLATFORM_POSIX=1)
target_compile_options(thirdparty PRIVATE -O2 -w)

file(GLOB_RECURSE CLIENT_FILES ${SRC}/client/*.cpp ${SRC}/framework/*.cpp ${SRC}/framework/*.c)
list(FILTER CLIENT_FILES EXCLUDE REGEX "/(rmlui|proxy)/")
list(FILTER CLIENT_FILES EXCLUDE REGEX "/platform/(win32|x11|android|unix)")
list(FILTER CLIENT_FILES EXCLUDE REGEX "/(consoleapplication|server)\\.cpp$")
if(NOT WEB_SOUND)
    list(FILTER CLIENT_FILES EXCLUDE REGEX "/sound/")
endif()

add_executable(backpackot ${SRC}/main.cpp ${CLIENT_FILES} ${SRC}/framework/proxy/proxy.cpp ${SRC}/framework/proxy/proxy_client.cpp)
target_include_directories(backpackot PRIVATE ${SRC} ${BOOST_INCLUDE})
target_link_libraries(backpackot PRIVATE thirdparty)
target_precompile_headers(backpackot PRIVATE $<$<COMPILE_LANGUAGE:CXX>:${SRC}/framework/pch.h>)
target_compile_definitions(backpackot PRIVATE
    CLIENT FW_GRAPHICS FW_NET FW_XML OPENGL_ES=2 NDEBUG
    BUILD_TYPE="web" BUILD_COMMIT="web" BUILD_REVISION=0
    BOOST_ASIO_DISABLE_THREADS BOOST_ALL_NO_LIB BOOST_ERROR_CODE_HEADER_ONLY)
target_compile_options(backpackot PRIVATE -O2 -Wno-everything)

target_link_options(backpackot PRIVATE
    -O2 -fwasm-exceptions -sSUPPORT_LONGJMP=wasm
    -sMIN_WEBGL_VERSION=2 -sMAX_WEBGL_VERSION=2 -sFULL_ES2=1
    -sALLOW_MEMORY_GROWTH=1 -sINITIAL_MEMORY=134217728 -sSTACK_SIZE=2097152
    -sFORCE_FILESYSTEM=1 -lidbfs.js
    -sEXIT_RUNTIME=0 -sINVOKE_RUN=0 -sENVIRONMENT=web
    -sEXPORTED_FUNCTIONS=_main,_malloc,_free
    -sEXPORTED_RUNTIME_METHODS=FS,IDBFS,callMain,stringToNewUTF8,UTF8ToString,HEAPU8,addRunDependency,removeRunDependency)
