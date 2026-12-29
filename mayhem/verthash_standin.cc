// Stand-in for Vertcoin's verthash.dat, installed before main() in every fuzz binary.
//
// Vertcoin's regtest (which every fuzz TestingSetup uses) hashes block headers with Verthash, and
// Verthash::Hash() reads a 1.2 GB generated data file from <datadir>/verthash.dat. The datadir of a
// TestingSetup is a fresh random temp directory, so the real file can never be found there and the
// first block read from disk throws "Verthash datafile not found" -> std::terminate, before any input
// is processed (utxo_snapshot, process_message, rpc, ... all die at start-up).
//
// Verthash.dat is only the table the PoW hash indexes into; the parsers and state machines fuzzed here do
// not depend on its content, and a 1.2 GB per-process table is not practical for fuzzing. We therefore
// load a small deterministic table through the class's own "datafile is in RAM" state, which makes
// Verthash::Hash() work unchanged (no upstream file is edited, no function is replaced).
//
// Second piece of start-up state: Vertcoin's CheckBlockHeader() (validation.cpp) looks the previous block up
// through the global `g_chainman`, which only AppInitMain() sets (init.cpp:1286). The fuzz/unit-test
// TestingSetup never does, so connecting the genesis block inside TestingSetup's constructor dereferences a
// null pointer (UBSan: "member access within null pointer of type 'ChainstateManager'"), killing every
// target that builds a chain (process_message*, rpc, utxo_snapshot, validation_load_mempool, ...). We
// give the global an empty, real ChainstateManager, as a started node would have one. Its block index is
// empty, so the lookup finds no previous block (height 0); on regtest the PoW hash does not depend on height.
#include <cstdint>
#include <cstdlib>
#include <string>

#include <fs.h>
#include <streams.h>
#include <uint256.h>
#include <util/system.h>
#include <crypto/tiny_sha3/sha3.h>
// The statics are private; set them directly, exactly as Verthash::LoadInRam() does.
#define private public
#include <crypto/verthash.h>
#undef private
#include <shutdown.h>
#include <validation.h>

extern ChainstateManager* g_chainman; // defined in init.cpp, set by AppInitMain()

namespace {
__attribute__((constructor)) void InstallVerthashStandIn()
{
    constexpr size_t kSize = 1 << 20;
    auto* table = static_cast<unsigned char*>(std::malloc(kSize));
    if (!table) std::abort();
    uint64_t x = 0x9E3779B97F4A7C15ULL; // xorshift64*, fixed seed
    for (size_t i = 0; i < kSize; ++i) {
        x ^= x >> 12; x ^= x << 25; x ^= x >> 27;
        table[i] = static_cast<unsigned char>((x * 0x2545F4914F6CDD1DULL) >> 56);
    }
    Verthash::datFile = table;
    Verthash::datFileSize = kSize;
    Verthash::datFileInRam = true;

    g_chainman = new ChainstateManager(); // intentionally never freed
}
} // namespace

// Third piece: AbortNode() (e.g. "Disk space is too low!" from FindBlockPos on a worker with little free space
// under the temp datadir) calls StartShutdown(), which writes to the shutdown pipe that only AppInit() creates
// (init.cpp:773); without it StartShutdown() hits assert(0) (shutdown.cpp:71) in the start-up code, before any
// input. Create the pipe as a started node would, so such an environmental failure is reported as the node's own
// abort and not as a crash in an uninitialised shutdown path.
// This must not be a constructor: shutdown.cpp's `static TokenPipeEnd g_shutdown_r/g_shutdown_w` are dynamically
// initialised (to fd -1) and, in this link, after our constructors, which silently discards the pipe. The link
// uses -Wl,--wrap=main (build.sh), so this runs after every static initialiser, right before the driver's main().
extern "C" int __real_main(int argc, char** argv);
extern "C" int __wrap_main(int argc, char** argv)
{
    if (!InitShutdownState()) std::abort();
    return __real_main(argc, argv);
}

// Fourth piece: the free-space check. TestingSetup mines/stores blocks, and FindBlockPos() asks
// CheckDiskSpace() (util/system.cpp: fs::space(dir).available >= 50 MiB + chunk) about the worker's temp dir.
// A Mayhem worker with a small /tmp fails it ("Error: Disk space is too low!") and the setup aborts before any
// input is read (validation-load-mempool run #3, defect 4061307). Free space on the worker is environment, not
// fuzz input, so the fuzz link reports enough space (-Wl,--wrap=<mangled CheckDiskSpace>, build.sh), like a
// mocked statvfs() would. Only this free-space query is replaced; block storage and everything it feeds are
// the project's own code, and a really full disk still fails the writes themselves.
bool WrapCheckDiskSpace(const fs::path& dir, uint64_t additional_bytes) asm("__wrap__Z14CheckDiskSpaceRKN2fs4pathEm");
bool WrapCheckDiskSpace(const fs::path&, uint64_t) { return true; }
