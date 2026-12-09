// SPDX-License-Identifier: BSD-3-Clause-Clear
#include <IOKit/IODeviceTreeSupport.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOService.h>
#include <kern/clock.h>
#include <pexpert/pexpert.h>
#include <sys/proc.h>

class GoldenGateTrace : public IOService {
    OSDeclareDefaultStructors(GoldenGateTrace)

public:
    bool start(IOService *provider) override;

private:
    static void recordBoot(void *context, wait_result_t);
    void save();
    void record(uint64_t &checkpoint);

    uint64_t ioKit, pciBridge, nvme, bsd, pid1, framebuffer;
    unsigned tag;
    bool pending;
};

OSDefineMetaClassAndStructors(GoldenGateTrace, IOService)

bool GoldenGateTrace::start(IOService *provider)
{
    if (!IOService::start(provider) || !PE_parse_boot_argn("ggtrace", &tag, sizeof(tag)) || !tag)
        return false;

    ioKit = pciBridge = nvme = bsd = pid1 = framebuffer = 0;
    pending = false;
    record(ioKit);
    retain();
    thread_t thread;
    if (kernel_thread_start(recordBoot, this, &thread) != KERN_SUCCESS) {
        release();
        return false;
    }
    thread_deallocate(thread);
    return true;
}

void GoldenGateTrace::record(uint64_t &checkpoint)
{
    if (!checkpoint) {
        uint64_t ns;
        absolutetime_to_nanoseconds(mach_absolute_time(), &ns);
        checkpoint = ns / NSEC_PER_MSEC + 1;
        pending = true;
    }
}

void GoldenGateTrace::save()
{
    IORegistryEntry *options = IORegistryEntry::fromPath("/options", gIODTPlane);
    if (!options)
        return;
    constexpr auto variable = "gg27trace";
    char text[192];
    snprintf(text, sizeof(text), "tag=%u iokit=%llu pci-bridge=%llu nvme=%llu iobsd=%llu pid1=%llu nmx-fb=%llu",
             tag, ioKit, pciBridge, nvme, bsd, pid1, framebuffer);
    OSData *data = OSData::withBytes(text, static_cast<unsigned>(strlen(text)));
    if (data) {
        if (options->setProperty(variable, data)) {
            options->setProperty("IONVRAM-FORCESYNCNOW-PROPERTY", variable);
            pending = false;
        }
        data->release();
    }
    options->release();
}

void GoldenGateTrace::recordBoot(void *context, wait_result_t)
{
    auto *trace = static_cast<GoldenGateTrace *>(context);
    for (unsigned sample = 0; sample < 90; ++sample) {
        if (trace->pending)
            trace->save();
        IOService *resources = IOService::getResourceService();
        if (resources && resources->getProperty("IOBSD"))
            trace->record(trace->bsd);
        if (trace->bsd && !trace->pid1) {
            if (proc_t init = proc_find(1)) {
                trace->record(trace->pid1);
                proc_rele(init);
            }
        }
        IORegistryIterator *entries = IORegistryIterator::iterateOver(gIOServicePlane, kIORegistryIterateRecursively);
        if (entries) {
            while (IORegistryEntry *entry = entries->getNextObject()) {
                const char *name = entry->getMetaClass()->getClassName();
                if (!strcmp(name, "IOPCI2PCIBridge"))
                    trace->record(trace->pciBridge);
                else if (!strcmp(name, "IONVMeController"))
                    trace->record(trace->nvme);
                else if (!strcmp(name, "NMXGPUAMDFB"))
                    trace->record(trace->framebuffer);
            }
            entries->release();
        }
        if (trace->pciBridge && trace->nvme && trace->bsd && trace->pid1 && trace->framebuffer && !trace->pending)
            break;
        IOSleep(500);
    }
    trace->release();
}
