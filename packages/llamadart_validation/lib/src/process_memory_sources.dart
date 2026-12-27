/// Stable prefixes shared by the native counters and offline report grading.
const darwinFootprintPrefix = 'task_info(TASK_VM_INFO).phys_footprint';
const linuxFootprintPrefix = '/proc/self/status RssAnon + RssShmem + VmSwap';
const windowsFootprintPrefix = 'GetProcessMemoryInfo PROCESS_MEMORY_COUNTERS';
