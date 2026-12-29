#import <Metal/Metal.h>
#include "dispatch.h"

namespace {
#define HDRER_KERNEL_STRING(body) #body
#define HDRER_KERNEL(body) HDRER_KERNEL_STRING(body)
#define HDRER_FLOAT(v) as_type<float>(v)
#define HDRER_BITS(v) as_type<uint>(v)
constexpr char source[] =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "kernel void rankStack(device uint* data [[buffer(0)]],"
    "uint id [[thread_position_in_grid]]){"
#include "rank.inc"
    "}";
#undef HDRER_KERNEL

struct MetalRank {
    id<MTLCommandQueue> queue=nil;
    id<MTLComputePipelineState> pipeline=nil;
    id<MTLBuffer> buffer=nil;
    MetalRank(){
        id<MTLDevice> device=MTLCreateSystemDefaultDevice();
        NSError* error=nil;
        auto library=[device newLibraryWithSource:[NSString stringWithUTF8String:source]
                                         options:nil error:&error];
        auto fn=[library newFunctionWithName:@"rankStack"];
        if(!fn)return;
        pipeline=[device newComputePipelineStateWithFunction:fn error:&error];
        if(!pipeline||pipeline.maxTotalThreadsPerThreadgroup<64)return;
        queue=[device newCommandQueue];
        if(queue)buffer=[device newBufferWithLength:hdrer::rank_bytes
                                           options:MTLResourceStorageModeShared];
    }
    uint32_t* words(){return static_cast<uint32_t*>(buffer.contents);}
    bool run(unsigned pixels){
        @autoreleasepool {
            auto command=[queue commandBuffer];
            auto encoder=[command computeCommandEncoder];
            if(!encoder)return false;
            [encoder setComputePipelineState:pipeline];
            [encoder setBuffer:buffer offset:0 atIndex:0];
            [encoder dispatchThreadgroups:MTLSizeMake((pixels+63)/64,1,1)
                    threadsPerThreadgroup:MTLSizeMake(64,1,1)];
            [encoder endEncoding];
            [command commit];
            [command waitUntilCompleted];
            return command.status==MTLCommandBufferStatusCompleted;
        }
    }
};
}

bool hdrer::compute_stack(const hdrer_stack_frame* frames,size_t count,unsigned width,
    unsigned first,unsigned rows,hdrer_stack_mode mode,float* out,uint8_t* mask) noexcept {
    @autoreleasepool {
        try {return submit_rank<MetalRank>(frames,count,width,first,rows,mode,out,mask);}
        catch(...){return false;}
    }
}

bool hdrer::compute_hdr_tile(uint32_t* words,unsigned pixels,unsigned count) noexcept {
    try {return submit_hdr_tile<MetalRank>(words,pixels,count);}
    catch(...){return false;}
}

namespace hdrer {
bool compute_motion_tile(uint32_t* words,unsigned pixels,unsigned count) noexcept {
    try {return submit_hdr_tile<MetalRank>(words,pixels,count,101);} catch(...){return false;}
}
}
