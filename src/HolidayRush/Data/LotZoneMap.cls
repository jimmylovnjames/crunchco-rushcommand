/// Custom SCO extension table: maps SC_Data.ProductInventory lots to physical warehouse zones and racks.
Class HolidayRush.Data.LotZoneMap Extends (%Persistent, %JSON.Adaptor)
{

Property LotId As %String(MAXLEN = 128) [ Required ];

Property ProductId As %String(MAXLEN = 64) [ Required ];

Property ZoneId As %String(MAXLEN = 32) [ Required ];

Property RackBin As %String(MAXLEN = 32);

Property MoistureSensitivity As %String(MAXLEN = 16);

Index LotIdIdx On LotId [ Unique ];

Index ZoneIdx On ZoneId;

Index ProductIdx On ProductId;

}
