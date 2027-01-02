// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! USB facts both serial backends choose a device by.

/// WCH (Jiangsu Qinheng) USB vendor id.
pub(crate) const WCH_VID: u16 = 0x1a86;

/// The CH343, as in the UCI150. Only a preference between devices that would
/// all do: another WCH chip is used when there is no CH343.
pub(crate) const CH343_PID: u16 = 0x55d3;

/// Which USB socket a device is in: the bus, then the port at each hub.
/// Ordered, so that two devices of one kind are always tried the same way
/// round, however the system lists them.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct UsbPlace {
    pub bus: UsbBus,
    pub ports: Vec<u8>,
}

/// A USB bus. Kept as a number, because one bus is written `3`, `03` or `003`
/// depending on who lists it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum UsbBus {
    Number(u32),
    /// As on Windows, where a bus can have a name instead.
    Name(String),
}

impl UsbBus {
    /// The bus a listing writes in decimal, or names.
    // A Mac without the serial port listing reads only location IDs.
    #[cfg_attr(not(feature = "serial-tty"), allow(dead_code))]
    pub fn parse(text: &str) -> Self {
        text.parse()
            .map_or_else(|_| Self::Name(text.to_string()), Self::Number)
    }
}

#[cfg(feature = "serial-tty")]
impl UsbPlace {
    /// Where the device behind a serial port is, if the system said.
    pub fn of_port(info: &serialport::UsbPortInfo) -> Option<Self> {
        info.location.as_ref().map(|at| Self {
            bus: UsbBus::parse(at.bus_id()),
            ports: at.port_chain().to_vec(),
        })
    }
}

impl UsbPlace {
    /// Where a Mac's USB location ID says a device is: the bus in the top
    /// byte, then a port in each half-byte, with zeros after the last one.
    #[cfg(any(
        all(test, feature = "serial-tty"),
        all(feature = "serial-usb", target_os = "macos")
    ))]
    pub fn of_location_id(id: u32) -> Self {
        let [bus, rest @ ..] = id.to_be_bytes();
        let mut ports: Vec<u8> = rest.iter().flat_map(|b| [b >> 4, b & 0xf]).collect();
        while ports.last() == Some(&0) {
            ports.pop();
        }
        Self {
            bus: UsbBus::Number(bus.into()),
            ports,
        }
    }
}

#[cfg(all(test, feature = "serial-tty"))]
mod tests {
    use super::*;
    use serialport::{Location, UsbPortInfo};

    /// A location ID, and the bus and ports serialport gives for it on a Mac.
    const LOCATIONS: [(u32, &str, &[u8]); 4] = [
        (0x0011_0000, "0", &[1, 1]),
        (0x0311_3430, "3", &[1, 1, 3, 4, 3]),
        (0x1410_0000, "20", &[1]),
        (0x0000_0000, "0", &[]),
    ];

    fn port_at(location: Location) -> UsbPortInfo {
        UsbPortInfo {
            vid: WCH_VID,
            pid: CH343_PID,
            serial_number: None,
            manufacturer: None,
            product: None,
            location: Some(location),
        }
    }

    #[test]
    fn a_location_id_is_the_place_serialport_names() {
        for (id, bus, ports) in LOCATIONS {
            let port = port_at(Location::new(bus.to_string(), ports.to_vec()));
            assert_eq!(
                UsbPlace::of_port(&port),
                Some(UsbPlace::of_location_id(id)),
                "location ID {id:#010x}"
            );
        }
    }

    /// nusb pads a Linux bus number with zeros, serialport does not.
    #[test]
    fn a_bus_is_the_same_however_it_is_written() {
        assert_eq!(UsbBus::parse("000"), UsbBus::parse("0"));
        assert_eq!(UsbBus::parse("003"), UsbBus::parse("3"));
        assert_ne!(UsbBus::parse("0"), UsbBus::parse("1"));
        let named = UsbBus::parse("PCIROOT(0)");
        assert_eq!(named, UsbBus::Name("PCIROOT(0)".to_string()));
    }

    /// The table above is what serialport really does.
    #[cfg(target_os = "macos")]
    #[test]
    fn serialport_writes_the_bus_in_decimal() {
        for (id, bus, ports) in LOCATIONS {
            let location = Location::from_location_id(id);
            assert_eq!(location.bus_id(), bus, "location ID {id:#010x}");
            assert_eq!(location.port_chain(), ports, "location ID {id:#010x}");
        }
    }
}
