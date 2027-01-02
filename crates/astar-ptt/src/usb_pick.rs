// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Which USB device the raw-USB backend opens. Pure functions over what the
//! system lists: nothing here opens, or sends anything to, a device.

use std::fmt;

use crate::usb_id::{CH343_PID, UsbPlace, WCH_VID};

/// USB base class 0x09 = hub. The UCI150 puts its CH343 behind a WCH hub.
const USB_CLASS_HUB: u8 = 0x09;
/// USB base class 0x02 = CDC communication. `SET_CONTROL_LINE_STATE`, the
/// request that works the radio's key line, is addressed to this interface.
const USB_CLASS_CDC_COMM: u8 = 0x02;

/// Why no device was chosen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PickError {
    /// Nothing plugged in can be worked over raw USB.
    NoDevice,
    /// The chosen serial port is not there.
    PortNotConnected,
    /// The chosen serial port's device has no way to be keyed over raw USB.
    PortUnsupported,
    /// The chosen serial port could be more than one USB device.
    PortAmbiguous,
}

impl fmt::Display for PickError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::NoDevice => "no USB radio interface found",
            Self::PortNotConnected => "the chosen serial port is not connected",
            Self::PortUnsupported => {
                "the chosen serial port belongs to a device that cannot work a radio's PTT over USB"
            }
            Self::PortAmbiguous => "the chosen serial port matches more than one USB device",
        })
    }
}

/// A USB device as the system lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct UsbDevice {
    pub vid: u16,
    pub pid: u16,
    /// The device's own class.
    pub class: u8,
    /// Each interface's number and class.
    pub interfaces: Vec<(u8, u8)>,
    pub serial: Option<String>,
    pub place: Option<UsbPlace>,
}

impl UsbDevice {
    /// The interface to address key-line requests to, or `None` for a device
    /// this backend cannot drive.
    pub fn key_interface(&self) -> Option<u8> {
        let is_hub = self.class == USB_CLASS_HUB
            || self
                .interfaces
                .iter()
                .any(|&(_, class)| class == USB_CLASS_HUB);
        if self.vid != WCH_VID || is_hub {
            return None;
        }
        self.interfaces
            .iter()
            .find(|&&(_, class)| class == USB_CLASS_CDC_COMM)
            .map(|&(number, _)| number)
    }
}

/// The device to use when nobody chose one, as an index into `devices`: one
/// this backend can drive, a CH343 before any other, and the lowest socket of
/// several alike. `pick_wch_port` puts serial ports in the same order.
pub(crate) fn auto_pick(devices: &[UsbDevice]) -> Result<usize, PickError> {
    devices
        .iter()
        .enumerate()
        .filter(|(_, d)| d.key_interface().is_some())
        .min_by_key(|(_, d)| (d.pid != CH343_PID, &d.place))
        .map(|(i, _)| i)
        .ok_or(PickError::NoDevice)
}

/// The device behind the serial port at `path`, as an index into `devices`.
/// Never another device than that one: if it is gone, or cannot be driven,
/// this fails.
#[cfg(feature = "serial-tty")]
pub(crate) fn pick_for_port(
    path: &str,
    ports: &[serialport::SerialPortInfo],
    devices: &[UsbDevice],
) -> Result<usize, PickError> {
    let port = ports
        .iter()
        .find(|p| p.port_name == path)
        .ok_or(PickError::PortNotConnected)?;
    let serialport::SerialPortType::UsbPort(info) = &port.port_type else {
        return Err(PickError::PortUnsupported);
    };
    let mut behind = devices
        .iter()
        .enumerate()
        .filter(|(_, d)| is_behind(info, d));
    let (index, device) = behind.next().ok_or(PickError::PortNotConnected)?;
    if behind.next().is_some() {
        return Err(PickError::PortAmbiguous);
    }
    device
        .key_interface()
        .map(|_| index)
        .ok_or(PickError::PortUnsupported)
}

/// Whether a serial port with `info` is `device`'s. The socket settles it where
/// the system gives one for both, as macOS does; otherwise the serial number.
#[cfg(feature = "serial-tty")]
fn is_behind(info: &serialport::UsbPortInfo, device: &UsbDevice) -> bool {
    if (info.vid, info.pid) != (device.vid, device.pid) {
        return false;
    }
    match (UsbPlace::of_port(info), &device.place) {
        (Some(port), Some(device)) => port == *device,
        _ => info.serial_number == device.serial,
    }
}

/// The serial port of the device [`auto_pick`] chooses, to show by name.
#[cfg(feature = "serial-tty")]
pub(crate) fn auto_port(
    ports: &[serialport::SerialPortInfo],
    devices: &[UsbDevice],
) -> Option<String> {
    let device = &devices[auto_pick(devices).ok()?];
    ports
        .iter()
        .filter(|p| {
            matches!(&p.port_type, serialport::SerialPortType::UsbPort(info)
                if is_behind(info, device))
        })
        .map(|p| p.port_name.clone())
        .min()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::usb_id::UsbBus;

    fn at(ports: &[u8]) -> UsbPlace {
        UsbPlace {
            bus: UsbBus::Number(3),
            ports: ports.to_vec(),
        }
    }

    /// A UCI150's chip, and the same thing in another product.
    fn cdc(pid: u16, serial: &str, ports: &[u8]) -> UsbDevice {
        UsbDevice {
            vid: WCH_VID,
            pid,
            class: 0x02,
            interfaces: vec![(0, 0x02), (1, 0x0a)],
            serial: Some(serial.to_string()),
            place: Some(at(ports)),
        }
    }

    /// A CH340 programming cable: one vendor-specific interface, no serial.
    fn cable(ports: &[u8]) -> UsbDevice {
        UsbDevice {
            vid: WCH_VID,
            pid: 0x7523,
            class: 0xff,
            interfaces: vec![(0, 0xff)],
            serial: None,
            place: Some(at(ports)),
        }
    }

    fn hub() -> UsbDevice {
        UsbDevice {
            vid: WCH_VID,
            pid: 0x8091,
            class: USB_CLASS_HUB,
            interfaces: vec![(0, USB_CLASS_HUB)],
            serial: None,
            place: Some(at(&[1, 1])),
        }
    }

    /// The device picked, whichever way round the system lists them.
    fn auto(devices: &[UsbDevice]) -> Result<UsbDevice, PickError> {
        let forwards = auto_pick(devices).map(|i| devices[i].clone());
        let mut reversed = devices.to_vec();
        reversed.reverse();
        let backwards = auto_pick(&reversed).map(|i| reversed[i].clone());
        assert_eq!(forwards, backwards, "the listing's order decided");
        forwards
    }

    #[test]
    fn auto_passes_over_a_programming_cable() {
        let radio = cdc(CH343_PID, "A1", &[1, 2]);
        assert_eq!(auto(&[cable(&[1, 1]), hub(), radio.clone()]), Ok(radio));
    }

    #[test]
    fn auto_picks_nothing_when_only_a_cable_or_a_hub_is_there() {
        assert_eq!(auto(&[cable(&[1, 1]), hub()]), Err(PickError::NoDevice));
        assert_eq!(auto(&[]), Err(PickError::NoDevice));
    }

    #[test]
    fn auto_passes_over_another_makers_cdc_device() {
        let mut modem = cdc(CH343_PID, "A1", &[1]);
        modem.vid = 0x2341;
        assert_eq!(auto(&[modem]), Err(PickError::NoDevice));
    }

    #[test]
    fn auto_passes_over_a_device_that_lists_no_interfaces() {
        let mut unknown = cdc(CH343_PID, "A1", &[1]);
        unknown.interfaces.clear();
        assert_eq!(auto(&[unknown]), Err(PickError::NoDevice));
    }

    #[test]
    fn auto_takes_another_wch_cdc_chip_but_prefers_the_ch343() {
        let other = cdc(0x55d4, "B1", &[1]);
        let radio = cdc(CH343_PID, "A1", &[2]);
        assert_eq!(auto(std::slice::from_ref(&other)), Ok(other.clone()));
        assert_eq!(auto(&[other, radio.clone()]), Ok(radio));
    }

    #[test]
    fn auto_settles_two_alike_by_their_sockets() {
        let (near, far) = (cdc(CH343_PID, "B", &[1, 2]), cdc(CH343_PID, "A", &[1, 4]));
        assert_eq!(auto(&[far, near.clone()]), Ok(near));
    }

    #[test]
    fn key_requests_go_to_the_communication_interface() {
        let mut device = cdc(CH343_PID, "A1", &[1]);
        device.interfaces = vec![(0, 0xff), (2, 0x02), (3, 0x0a)];
        assert_eq!(device.key_interface(), Some(2));
    }

    #[cfg(feature = "serial-tty")]
    mod ports {
        use super::*;
        use serialport::{Location, SerialPortInfo, SerialPortType, UsbPortInfo};

        const RADIO: &str = "/dev/cu.wchusbserialA11";
        const CABLE: &str = "/dev/cu.wchusbserial3120";

        /// The port the system makes for `device`.
        fn port(path: &str, device: &UsbDevice) -> SerialPortInfo {
            SerialPortInfo {
                port_name: path.to_string(),
                port_type: SerialPortType::UsbPort(UsbPortInfo {
                    vid: device.vid,
                    pid: device.pid,
                    serial_number: device.serial.clone(),
                    manufacturer: None,
                    product: None,
                    location: device.place.clone().map(|p| {
                        let bus = match p.bus {
                            UsbBus::Number(n) => n.to_string(),
                            UsbBus::Name(name) => name,
                        };
                        Location::new(bus, p.ports)
                    }),
                }),
            }
        }

        #[test]
        fn a_chosen_port_picks_its_own_device() {
            let first = cdc(CH343_PID, "A1", &[1, 2]);
            let second = cdc(CH343_PID, "B1", &[1, 3]);
            let ports = [
                port(RADIO, &first),
                port("/dev/cu.wchusbserialB11", &second),
            ];
            let devices = [cable(&[2]), first, second];
            assert_eq!(pick_for_port(RADIO, &ports, &devices), Ok(1));
            assert_eq!(
                pick_for_port("/dev/cu.wchusbserialB11", &ports, &devices),
                Ok(2)
            );
        }

        #[test]
        fn a_chosen_cable_fails_and_the_radio_is_left_alone() {
            let (radio, cable) = (cdc(CH343_PID, "A1", &[1, 2]), cable(&[2]));
            let ports = [port(RADIO, &radio), port(CABLE, &cable)];
            assert_eq!(
                pick_for_port(CABLE, &ports, &[radio, cable]),
                Err(PickError::PortUnsupported)
            );
        }

        #[test]
        fn a_port_that_is_gone_fails_until_it_is_back() {
            let (gone, radio) = (cdc(CH343_PID, "B1", &[1, 3]), cdc(CH343_PID, "A1", &[1, 2]));
            let path = "/dev/cu.wchusbserialB11";
            assert_eq!(
                pick_for_port(path, &[port(RADIO, &radio)], std::slice::from_ref(&radio)),
                Err(PickError::PortNotConnected)
            );
            let ports = [port(RADIO, &radio), port(path, &gone)];
            assert_eq!(pick_for_port(path, &ports, &[radio, gone]), Ok(1));
        }

        /// Unplugged between the two listings.
        #[test]
        fn a_port_whose_device_has_just_gone_is_not_connected() {
            let (gone, other) = (cdc(CH343_PID, "A1", &[1]), cdc(CH343_PID, "B1", &[2]));
            assert_eq!(
                pick_for_port(RADIO, &[port(RADIO, &gone)], &[other]),
                Err(PickError::PortNotConnected)
            );
        }

        #[test]
        fn a_port_that_is_not_usb_is_unsupported() {
            let radio = cdc(CH343_PID, "A1", &[1]);
            let bluetooth = SerialPortInfo {
                port_name: "/dev/cu.M250".to_string(),
                port_type: SerialPortType::BluetoothPort,
            };
            assert_eq!(
                pick_for_port("/dev/cu.M250", &[bluetooth], &[radio]),
                Err(PickError::PortUnsupported)
            );
        }

        /// As a Mac lists one radio interface on each of three buses: the
        /// device by its location ID, the port with serialport's bus number.
        #[test]
        fn a_radio_is_found_on_any_bus() {
            for (id, bus) in [(0x0012_0000, "0"), (0x0312_0000, "3"), (0x1412_0000, "20")] {
                let mut radio = cdc(CH343_PID, "A1", &[1, 2]);
                radio.place = Some(UsbPlace::of_location_id(id));
                let mut listed = port(RADIO, &radio);
                if let SerialPortType::UsbPort(info) = &mut listed.port_type {
                    info.location = Some(Location::new(bus.to_string(), vec![1, 2]));
                }
                let (ports, devices) = ([listed], [radio]);
                assert_eq!(pick_for_port(RADIO, &ports, &devices), Ok(0), "bus {bus}");
                assert_eq!(
                    auto_port(&ports, &devices).as_deref(),
                    Some(RADIO),
                    "bus {bus}"
                );
            }
        }

        /// Two alike with one serial number between them: the socket decides.
        #[test]
        fn the_socket_tells_devices_with_one_serial_number_apart() {
            let (a, b) = (cdc(CH343_PID, "0", &[1]), cdc(CH343_PID, "0", &[2]));
            let ports = [port(RADIO, &b)];
            assert_eq!(pick_for_port(RADIO, &ports, &[a, b]), Ok(1));
        }

        /// A system that does not say where a port's device is.
        #[test]
        fn without_a_socket_the_serial_number_decides_or_nothing_does() {
            let (mut a, mut b) = (cdc(CH343_PID, "A1", &[1]), cdc(CH343_PID, "B1", &[2]));
            a.place = None;
            b.place = None;
            let ports = [port(RADIO, &b)];
            assert_eq!(pick_for_port(RADIO, &ports, &[a.clone(), b.clone()]), Ok(1));
            a.serial = None;
            b.serial = None;
            let ports = [port(RADIO, &b)];
            assert_eq!(
                pick_for_port(RADIO, &ports, &[a, b]),
                Err(PickError::PortAmbiguous)
            );
        }

        #[test]
        fn the_named_port_is_the_picked_devices() {
            let (radio, cable) = (cdc(CH343_PID, "A1", &[1, 2]), cable(&[1, 1]));
            let ports = [port(CABLE, &cable), port(RADIO, &radio)];
            let devices = [cable.clone(), radio];
            assert_eq!(auto_port(&ports, &devices).as_deref(), Some(RADIO));
            assert_eq!(
                auto_port(&[port(CABLE, &cable)], &[cable]),
                None,
                "a cable raw USB cannot drive is not named as found"
            );
        }

        /// Both backends settle on one device, in every order.
        #[test]
        fn the_tty_path_prefers_the_same_device() {
            let radio = cdc(CH343_PID, "A1", &[2, 1]);
            let other = cdc(0x55d4, "01", &[1]);
            let twin = cdc(CH343_PID, "01", &[2, 2]);
            let all = [
                ("/dev/cu.wchusbserial1", cable(&[1, 1])),
                ("/dev/cu.wchusbserial2", other),
                ("/dev/cu.wchusbserial3", twin),
                ("/dev/cu.wchusbserial4", radio),
            ];
            let mut ports: Vec<_> = all.iter().map(|(path, d)| port(path, d)).collect();
            let mut devices: Vec<_> = all.iter().map(|(_, d)| d.clone()).collect();
            for _ in 0..2 {
                let tty = crate::uci150::pick_wch_port(&ports);
                assert_eq!(tty.as_deref(), Some("/dev/cu.wchusbserial4"));
                assert_eq!(auto_port(&ports, &devices), tty);
                ports.reverse();
                devices.reverse();
            }
        }
    }
}
