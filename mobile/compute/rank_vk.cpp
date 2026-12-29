#include <vulkan/vulkan.h>
#include "dispatch.h"

namespace {
constexpr uint32_t shader[] =
#include "rank_spv.inc"
;

struct VulkanRank {
    VkInstance instance{};
    VkDevice device{};
    VkQueue queue{};
    VkBuffer buffer{};
    VkDeviceMemory memory{};
    VkDescriptorSetLayout layout{};
    VkDescriptorPool pool{};
    VkPipelineLayout pl{};
    VkShaderModule module{};
    VkPipeline pipeline{};
    VkCommandPool commands{};
    VkCommandBuffer cmd{};
    VkDescriptorSet set{};
    VkFence fence{};
    void* mapped=nullptr;
    bool ready=false;

    VulkanRank(){
        VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
        if(vkCreateInstance(&info,nullptr,&instance)!=VK_SUCCESS)return;
        uint32_t count=8;
        VkPhysicalDevice devices[8];
        if(vkEnumeratePhysicalDevices(instance,&count,devices)!=VK_SUCCESS)return;
        for(unsigned i=0;i<count;++i){
            VkPhysicalDeviceProperties props;
            vkGetPhysicalDeviceProperties(devices[i],&props);
            #ifndef HDRER_TEST_ICD
            if(props.deviceType==VK_PHYSICAL_DEVICE_TYPE_CPU)continue;
#endif
            if(props.limits.maxStorageBufferRange<hdrer::rank_bytes)continue;
            uint32_t n=32;
            VkQueueFamilyProperties families[32];
            vkGetPhysicalDeviceQueueFamilyProperties(devices[i],&n,families);
            for(unsigned j=0;j<n;++j)if(families[j].queueFlags&VK_QUEUE_COMPUTE_BIT){
                ready=init(devices[i],j);
                return;
            }
        }
    }
#define CHECK(call) do {if((call)!=VK_SUCCESS)return false;} while(false)
    bool init(VkPhysicalDevice gpu,uint32_t family){
        float priority=1;
        VkDeviceQueueCreateInfo q{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
        q.queueFamilyIndex=family;q.queueCount=1;q.pQueuePriorities=&priority;
        VkDeviceCreateInfo d{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
        d.queueCreateInfoCount=1;d.pQueueCreateInfos=&q;
        CHECK(vkCreateDevice(gpu,&d,nullptr,&device));
        vkGetDeviceQueue(device,family,0,&queue);
        VkBufferCreateInfo b{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
        b.size=hdrer::rank_bytes;b.usage=VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
        CHECK(vkCreateBuffer(device,&b,nullptr,&buffer));
        VkMemoryRequirements req;
        vkGetBufferMemoryRequirements(device,buffer,&req);
        VkPhysicalDeviceMemoryProperties mem;
        vkGetPhysicalDeviceMemoryProperties(gpu,&mem);
        constexpr auto flags=VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT|VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
        unsigned index=0;
        for(;index<mem.memoryTypeCount;++index)
            if((req.memoryTypeBits&(1u<<index))&&
               (mem.memoryTypes[index].propertyFlags&flags)==flags)break;
        if(index==mem.memoryTypeCount)return false;
        VkMemoryAllocateInfo alloc{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
        alloc.allocationSize=req.size;alloc.memoryTypeIndex=index;
        CHECK(vkAllocateMemory(device,&alloc,nullptr,&memory));
        CHECK(vkBindBufferMemory(device,buffer,memory,0));
        CHECK(vkMapMemory(device,memory,0,b.size,0,&mapped));

        VkDescriptorSetLayoutBinding binding{0,VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1,VK_SHADER_STAGE_COMPUTE_BIT,nullptr};
        VkDescriptorSetLayoutCreateInfo l{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
        l.bindingCount=1;l.pBindings=&binding;
        CHECK(vkCreateDescriptorSetLayout(device,&l,nullptr,&layout));
        VkDescriptorPoolSize size{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1};
        VkDescriptorPoolCreateInfo p{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
        p.maxSets=1;p.poolSizeCount=1;p.pPoolSizes=&size;
        CHECK(vkCreateDescriptorPool(device,&p,nullptr,&pool));
        VkDescriptorSetAllocateInfo a{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
        a.descriptorPool=pool;a.descriptorSetCount=1;a.pSetLayouts=&layout;
        CHECK(vkAllocateDescriptorSets(device,&a,&set));
        VkDescriptorBufferInfo bi{buffer,0,b.size};
        VkWriteDescriptorSet w{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
        w.dstSet=set;w.descriptorCount=1;w.descriptorType=size.type;w.pBufferInfo=&bi;
        vkUpdateDescriptorSets(device,1,&w,0,nullptr);
        VkPipelineLayoutCreateInfo pi{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
        pi.setLayoutCount=1;pi.pSetLayouts=&layout;
        CHECK(vkCreatePipelineLayout(device,&pi,nullptr,&pl));
        VkShaderModuleCreateInfo sm{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
        sm.codeSize=sizeof(shader);sm.pCode=shader;
        CHECK(vkCreateShaderModule(device,&sm,nullptr,&module));
        VkComputePipelineCreateInfo cp{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
        cp.layout=pl;cp.stage.sType=VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
        cp.stage.stage=VK_SHADER_STAGE_COMPUTE_BIT;cp.stage.module=module;cp.stage.pName="main";
        CHECK(vkCreateComputePipelines(device,VK_NULL_HANDLE,1,&cp,nullptr,&pipeline));
        VkCommandPoolCreateInfo pc{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
        pc.queueFamilyIndex=family;pc.flags=VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
        CHECK(vkCreateCommandPool(device,&pc,nullptr,&commands));
        VkCommandBufferAllocateInfo ca{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
        ca.commandPool=commands;ca.commandBufferCount=1;
        CHECK(vkAllocateCommandBuffers(device,&ca,&cmd));
        VkFenceCreateInfo fi{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
        CHECK(vkCreateFence(device,&fi,nullptr,&fence));
        return true;
    }
    uint32_t* words(){return ready?static_cast<uint32_t*>(mapped):nullptr;}
    bool run(unsigned pixels){
        ready=false;
        CHECK(vkResetFences(device,1,&fence));
        CHECK(vkResetCommandBuffer(cmd, 0));
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        CHECK(vkBeginCommandBuffer(cmd,&begin));
        vkCmdBindPipeline(cmd,VK_PIPELINE_BIND_POINT_COMPUTE,pipeline);
        vkCmdBindDescriptorSets(cmd,VK_PIPELINE_BIND_POINT_COMPUTE,pl,0,1,&set,0,nullptr);
        vkCmdDispatch(cmd,(pixels+63)/64,1,1);
        VkMemoryBarrier barrier{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        barrier.srcAccessMask=VK_ACCESS_SHADER_WRITE_BIT;
        barrier.dstAccessMask=VK_ACCESS_HOST_READ_BIT;
        vkCmdPipelineBarrier(cmd,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,VK_PIPELINE_STAGE_HOST_BIT,
                             0,1,&barrier,0,nullptr,0,nullptr);
        CHECK(vkEndCommandBuffer(cmd));
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.commandBufferCount=1;submit.pCommandBuffers=&cmd;
        CHECK(vkQueueSubmit(queue,1,&submit,fence));
        CHECK(vkWaitForFences(device,1,&fence,VK_TRUE,2000000000ull));
        ready=true;
        return true;
    }
#undef CHECK
    ~VulkanRank(){
        if(device){
            vkDeviceWaitIdle(device);
            if(mapped)vkUnmapMemory(device,memory);
            vkDestroyFence(device,fence,nullptr);
            vkDestroyCommandPool(device,commands,nullptr);
            vkDestroyPipeline(device,pipeline,nullptr);
            vkDestroyShaderModule(device,module,nullptr);
            vkDestroyPipelineLayout(device,pl,nullptr);
            vkDestroyDescriptorPool(device,pool,nullptr);
            vkDestroyDescriptorSetLayout(device,layout,nullptr);
            vkDestroyBuffer(device,buffer,nullptr);
            vkFreeMemory(device,memory,nullptr);
            vkDestroyDevice(device,nullptr);
        }
        if(instance)vkDestroyInstance(instance,nullptr);
    }
};
}

bool hdrer::compute_stack(const hdrer_stack_frame* frames,size_t count,unsigned width,
    unsigned first,unsigned rows,hdrer_stack_mode mode,float* out,uint8_t* mask) noexcept {
    try {return submit_rank<VulkanRank>(frames,count,width,first,rows,mode,out,mask);}
    catch(...){return false;}
}

bool hdrer::compute_hdr_tile(uint32_t* words,unsigned pixels,unsigned count) noexcept {
    try {return submit_hdr_tile<VulkanRank>(words,pixels,count);}
    catch(...){return false;}
}

namespace hdrer {
bool compute_motion_tile(uint32_t* words,unsigned pixels,unsigned count) noexcept {
    try {return submit_hdr_tile<VulkanRank>(words,pixels,count,101);} catch(...){return false;}
}
}
