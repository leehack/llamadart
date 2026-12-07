// Models litert-lm-native's engine owner slot (bridge/engine_slot.h, ABI 1).
// -DOMIT_ENGINE_SLOT drops every export, -DOMIT_ENGINE_SLOT_FORGET one of
// them, and -DENGINE_SLOT_ABI=<n> changes the reported version.
// -DSLOT_OVER_NPU_PLACEMENT builds the slot over the NPU placement fixture, and
// leaves out what only the asynchronous creation fixture provides.
#ifdef SLOT_OVER_NPU_PLACEMENT
#include "c_api_v1_npu_placement.c"
#else
#include "c_api_v1_async_create.c"
#endif
#include <pthread.h>
#include <stdint.h>

#ifndef ENGINE_SLOT_ABI
#define ENGINE_SLOT_ABI 1
#endif

static _Atomic int slots_created, slots_freed, slots_released, forget_violations, stale_calls;
// A slot is freed memory once both references are gone, so a finalizer that
// still calls release or forget on it is counted instead of dereferenced.
static pthread_mutex_t freed_mutex=PTHREAD_MUTEX_INITIALIZER;
static const void *freed_slots[64];
static int freed_count;
static void freed_remember(const void *slot) {
 pthread_mutex_lock(&freed_mutex);
 if(freed_count<64)freed_slots[freed_count++]=slot;
 pthread_mutex_unlock(&freed_mutex);
}
static void freed_forget(const void *slot) {
 pthread_mutex_lock(&freed_mutex);
 for(int i=0;i<freed_count;i++)if(freed_slots[i]==slot)freed_slots[i]=NULL;
 pthread_mutex_unlock(&freed_mutex);
}
static int freed_contains(const void *slot) {
 int found=0;
 pthread_mutex_lock(&freed_mutex);
 for(int i=0;i<freed_count;i++)if(freed_slots[i]==slot)found=1;
 pthread_mutex_unlock(&freed_mutex);
 if(found)atomic_fetch_add(&stale_calls,1);
 return found;
}
void fixture_slot_reset(void) {
 atomic_store(&slots_created,0);atomic_store(&slots_freed,0);atomic_store(&slots_released,0);atomic_store(&forget_violations,0);atomic_store(&stale_calls,0);
 pthread_mutex_lock(&freed_mutex);freed_count=0;pthread_mutex_unlock(&freed_mutex);
}
int fixture_slot_created(void) { return atomic_load(&slots_created); }
int fixture_slot_freed(void) { return atomic_load(&slots_freed); }
int fixture_slot_released(void) { return atomic_load(&slots_released); }
int fixture_slot_stale_calls(void) { return atomic_load(&stale_calls); }
int fixture_slot_forget_violations(void) { return atomic_load(&forget_violations); }

#ifndef SLOT_OVER_NPU_PLACEMENT
static void *release_after_thread(void *argument) {
 usleep((useconds_t)(intptr_t)argument*1000);
 atomic_store(&async_hold,0);
 return NULL;
}
// Keeps a create blocked in fixture_async_hold until the deadline, so a test
// can end the program while the create is still running.
void fixture_release_after(int milliseconds) {
 pthread_t thread;
 assert(!pthread_create(&thread,NULL,release_after_thread,(void *)(intptr_t)milliseconds));
 assert(!pthread_detach(thread));
}

static void report_engines_at_exit(void) {
 if(!getenv("LLAMADART_FIXTURE_ENGINE_EXIT"))return;
 int created=atomic_load(&engines_created),deleted=atomic_load(&engines_deleted);
 fprintf(stderr,"ENGINE_EXIT live=%d created=%d deleted=%d\n",created-deleted,created,deleted);
 fprintf(stderr,"SLOT_EXIT created=%d freed=%d released=%d stale_calls=%d\n",atomic_load(&slots_created),atomic_load(&slots_freed),atomic_load(&slots_released),atomic_load(&stale_calls));
}
// Stands in for a driver's exit handler: it sees the engines still alive at C exit().
__attribute__((constructor)) static void install_exit_report(void) { atexit(report_engines_at_exit); }
#endif

#ifndef OMIT_ENGINE_SLOT
typedef struct {
 pthread_mutex_t mutex;
 int references, owner_released, used, create_returned;
 void *engine;
} engine_slot;

static void slot_unreference(engine_slot *slot) {
 pthread_mutex_lock(&slot->mutex);
 int last=--slot->references==0;
 pthread_mutex_unlock(&slot->mutex);
 if(last) {
  freed_remember(slot);
  pthread_mutex_destroy(&slot->mutex);free(slot);atomic_fetch_add(&slots_freed,1);
 }
}

int32_t litert_lm_native_engine_slot_abi_version(void) { return ENGINE_SLOT_ABI; }

void *litert_lm_native_engine_slot_create(void) {
 engine_slot *slot=calloc(1,sizeof *slot);
 freed_forget(slot);
 pthread_mutex_init(&slot->mutex,NULL);slot->references=2;
 atomic_fetch_add(&slots_created,1);
 return slot;
}

int litert_lm_native_engine_slot_create_engine(void *opaque,const void *settings) {
 engine_slot *slot=opaque;
 if(!slot || !settings)return 3;
 pthread_mutex_lock(&slot->mutex);
 if(slot->used) {
  pthread_mutex_unlock(&slot->mutex);return 3;
 }
 slot->used=1;int refused=slot->owner_released;
 pthread_mutex_unlock(&slot->mutex);
 if(refused) {
  slot_unreference(slot);return 3;
 }
 void *engine=NULL;
 int status=litert_lm_engine_create((void *)settings,&engine);
 pthread_mutex_lock(&slot->mutex);
 int abandoned=slot->owner_released;
 if(!abandoned)slot->engine=engine;
 slot->create_returned=1;
 pthread_mutex_unlock(&slot->mutex);
 if(abandoned && engine)litert_lm_engine_delete(engine);
 slot_unreference(slot);
 return status;
}

void *litert_lm_native_engine_slot_engine(const void *opaque) {
 engine_slot *slot=(engine_slot *)opaque;
 if(!slot)return NULL;
 pthread_mutex_lock(&slot->mutex);
 void *engine=slot->engine;
 pthread_mutex_unlock(&slot->mutex);
 return engine;
}

void litert_lm_native_engine_slot_release(void *opaque) {
 engine_slot *slot=opaque;
 if(!slot || freed_contains(slot))return;
 pthread_mutex_lock(&slot->mutex);
 if(slot->owner_released) {
  pthread_mutex_unlock(&slot->mutex);return;
 }
 slot->owner_released=1;atomic_fetch_add(&slots_released,1);
 void *engine=slot->engine;slot->engine=NULL;
 pthread_mutex_unlock(&slot->mutex);
 if(engine)litert_lm_engine_delete(engine);
 slot_unreference(slot);
}

#ifndef OMIT_ENGINE_SLOT_FORGET
// Like the native one, this loses an engine that a still-running create stores
// afterwards; the violation counter makes that ordering error observable.
void litert_lm_native_engine_slot_forget(void *opaque) {
 engine_slot *slot=opaque;
 if(!slot || freed_contains(slot))return;
 pthread_mutex_lock(&slot->mutex);
 if(!slot->create_returned)atomic_fetch_add(&forget_violations,1);
 slot->engine=NULL;
 pthread_mutex_unlock(&slot->mutex);
 litert_lm_native_engine_slot_release(slot);
}
#endif
#endif
