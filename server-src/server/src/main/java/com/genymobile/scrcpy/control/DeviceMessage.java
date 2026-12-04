package com.genymobile.scrcpy.control;

public final class DeviceMessage {

    public static final int TYPE_CLIPBOARD = 0;
    public static final int TYPE_ACK_CLIPBOARD = 1;
    public static final int TYPE_UHID_OUTPUT = 2;
    public static final int TYPE_DXM_PONG = 100; // DX Manager extension
    public static final int TYPE_DXM_PHONE_STATUS = 101; // DX Manager: bit 0 interactive, bit 1 locked

    private int type;
    private String text;
    private long sequence;
    private int id;
    private byte[] data;
    private long date;

    private DeviceMessage() {
    }

    public static DeviceMessage createDxmPhoneStatus(boolean interactive, boolean locked) {
        DeviceMessage event = new DeviceMessage();
        event.type = TYPE_DXM_PHONE_STATUS;
        event.id = (interactive ? 1 : 0) | (locked ? 2 : 0);
        return event;
    }

    public static DeviceMessage createClipboard(String text) {
        DeviceMessage event = new DeviceMessage();
        event.type = TYPE_CLIPBOARD;
        event.text = text;
        return event;
    }

    public static DeviceMessage createAckClipboard(long sequence) {
        DeviceMessage event = new DeviceMessage();
        event.type = TYPE_ACK_CLIPBOARD;
        event.sequence = sequence;
        return event;
    }

    public static DeviceMessage createUhidOutput(int id, byte[] data) {
        DeviceMessage event = new DeviceMessage();
        event.type = TYPE_UHID_OUTPUT;
        event.id = id;
        event.data = data;
        return event;
    }

    public static DeviceMessage createDxmPong(long clientDate, long deviceDate) {
        DeviceMessage event = new DeviceMessage();
        event.type = TYPE_DXM_PONG;
        event.sequence = clientDate;
        event.date = deviceDate;
        return event;
    }

    public long getDate() {
        return date;
    }

    public int getType() {
        return type;
    }

    public String getText() {
        return text;
    }

    public long getSequence() {
        return sequence;
    }

    public int getId() {
        return id;
    }

    public byte[] getData() {
        return data;
    }
}
