//! DirectML on WARP, Windows' graphics card in software. ONNX Runtime takes only real ones by itself.

use std::ffi::c_void;
use std::ptr::null_mut;

use ort::session::builder::SessionBuilder;
use ort::AsPointer;
use windows::core::{s, w, Interface, GUID, HRESULT};
use windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_11_0;
use windows::Win32::Graphics::Direct3D12::{
    D3D12CreateDevice, ID3D12CommandQueue, ID3D12Device, D3D12_COMMAND_LIST_TYPE_DIRECT,
    D3D12_COMMAND_QUEUE_DESC,
};
use windows::Win32::Graphics::Dxgi::{CreateDXGIFactory2, IDXGIAdapter, IDXGIFactory4};
use windows::Win32::AI::MachineLearning::DirectML::{
    IDMLDevice, DML_CREATE_DEVICE_FLAGS, DML_CREATE_DEVICE_FLAG_NONE, DML_FEATURE_LEVEL,
    DML_FEATURE_LEVEL_5_0,
};

use windows::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress};

use crate::{Error, Result};

/// `DMLCreateDevice1`
type CreateDevice = unsafe extern "system" fn(
    *mut c_void,
    DML_CREATE_DEVICE_FLAGS,
    DML_FEATURE_LEVEL,
    *const GUID,
    *mut *mut c_void,
) -> HRESULT;

pub fn add_to(mut options: SessionBuilder) -> Result<SessionBuilder> {
    let (device, queue) = make().map_err(|e| Error::Model(e.to_string()))?;
    let api = ort::ep::directml::api().ok_or_else(|| Error::Model("no DirectML".into()))?;
    // It keeps references of its own to both.
    let status = unsafe {
        (api.SessionOptionsAppendExecutionProvider_DML1)(
            options.ptr_mut(),
            device.as_raw().cast(),
            queue.as_raw().cast(),
        )
    };
    unsafe { ort::Error::result_from_status(status) }?;
    Ok(options)
}

fn make() -> windows::core::Result<(IDMLDevice, ID3D12CommandQueue)> {
    unsafe {
        let factory: IDXGIFactory4 = CreateDXGIFactory2(Default::default())?;
        let adapter: IDXGIAdapter = factory.EnumWarpAdapter()?;
        let mut d3d: Option<ID3D12Device> = None;
        D3D12CreateDevice(&adapter, D3D_FEATURE_LEVEL_11_0, &mut d3d)?;
        let d3d = d3d.expect("a device, as there was no error");
        let queue = d3d.CreateCommandQueue(&D3D12_COMMAND_QUEUE_DESC {
            Type: D3D12_COMMAND_LIST_TYPE_DIRECT,
            ..Default::default()
        })?;
        // Named, not linked: Windows would load a DirectML of its own at the start, and ONNX Runtime take that one.
        let create = GetProcAddress(
            GetModuleHandleW(w!("DirectML.dll"))?,
            s!("DMLCreateDevice1"),
        )
        .ok_or_else(windows::core::Error::from_thread)?;
        let create: CreateDevice = std::mem::transmute(create);
        let mut device = null_mut();
        create(
            d3d.as_raw(),
            DML_CREATE_DEVICE_FLAG_NONE,
            DML_FEATURE_LEVEL_5_0,
            &IDMLDevice::IID,
            &mut device,
        )
        .ok()?;
        Ok((IDMLDevice::from_raw(device), queue))
    }
}
