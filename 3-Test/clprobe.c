#define CL_TARGET_OPENCL_VERSION 300
#include <CL/cl.h>
#include <stdio.h>

int main(void)
{
    cl_uint nplat = 0;
    cl_platform_id plats[8];
    cl_int err = clGetPlatformIDs(8, plats, &nplat);
    printf("clGetPlatformIDs err=%d nplat=%u\n", err, nplat);
    if (err != CL_SUCCESS) return 1;

    for (cl_uint p = 0; p < nplat; p++) {
        char buf[256];
        clGetPlatformInfo(plats[p], CL_PLATFORM_NAME, sizeof buf, buf, NULL);
        printf("platform[%u] = %s\n", p, buf);

        cl_uint ndev = 0;
        cl_device_id devs[8];
        err = clGetDeviceIDs(plats[p], CL_DEVICE_TYPE_ALL, 8, devs, &ndev);
        printf("  clGetDeviceIDs err=%d ndev=%u\n", err, ndev);
        for (cl_uint d = 0; d < ndev; d++) {
            cl_ulong gmem = 0;
            cl_uint cus = 0;
            clGetDeviceInfo(devs[d], CL_DEVICE_NAME, sizeof buf, buf, NULL);
            printf("  device[%u] name=%s\n", d, buf);
            clGetDeviceInfo(devs[d], CL_DEVICE_VERSION, sizeof buf, buf, NULL);
            printf("            version=%s\n", buf);
            clGetDeviceInfo(devs[d], CL_DEVICE_GLOBAL_MEM_SIZE, sizeof gmem, &gmem, NULL);
            clGetDeviceInfo(devs[d], CL_DEVICE_MAX_COMPUTE_UNITS, sizeof cus, &cus, NULL);
            printf("            global_mem=%llu MiB  compute_units=%u\n",
                   (unsigned long long)(gmem >> 20), cus);

            /* Prove we can actually create a context + queue, not just enumerate. */
            cl_context ctx = clCreateContext(NULL, 1, &devs[d], NULL, NULL, &err);
            printf("            clCreateContext err=%d\n", err);
            if (err == CL_SUCCESS) {
                cl_command_queue q = clCreateCommandQueue(ctx, devs[d], 0, &err);
                printf("            clCreateCommandQueue err=%d\n", err);
                if (err == CL_SUCCESS) clReleaseCommandQueue(q);
                clReleaseContext(ctx);
            }
        }
    }
    return 0;
}
