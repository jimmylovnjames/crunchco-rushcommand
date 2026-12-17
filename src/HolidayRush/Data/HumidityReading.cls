/// Custom SCO extension table: hourly outdoor + indoor warehouse zone humidity readings.
Class HolidayRush.Data.HumidityReading Extends (%Persistent, %JSON.Adaptor)
{

Property ReadingId As %String(MAXLEN = 64) [ Required ];

Property LocationId As %String(MAXLEN = 64) [ Required ];

Property ZoneId As %String(MAXLEN = 32) [ Required ];

Property RecordedAt As %TimeStamp [ Required ];

Property OutdoorHumidityPct As %Numeric(SCALE = 2);

Property ZoneHumidityPct As %Numeric(SCALE = 2) [ Required ];

Property TempC As %Numeric(SCALE = 2);

Property DewPointC As %Numeric(SCALE = 2);

Property Source As %String(MAXLEN = 64);

Property AlertTriggered As %Boolean [ InitialExpression = 0 ];

Index ReadingIdIdx On ReadingId [ Unique ];

Index ZoneTimeIdx On (ZoneId, RecordedAt);

}
